`timescale 1ns/1ps
`default_nettype none

// Link with the test-only marker core. Every check uses a public bus pin.
module tb_matrix_processor;
    localparam [63:0] A = 64'h1_0000_1000, B = 64'h2_0000_2000, C = 64'h3_0000_3000;
    logic clk, rst;
    logic [31:0] s_axil_awaddr, s_axil_wdata;
    logic s_axil_awvalid, s_axil_wvalid, s_axil_arvalid;
    wire [31:0] s_axil_araddr = 4;
    wire [3:0] s_axil_wstrb = 4'hf;
    wire s_axil_rready = 1, s_axil_bready = 1;
    wire s_axil_awready, s_axil_wready, s_axil_bvalid, s_axil_arready, s_axil_rvalid;
    wire [1:0] s_axil_bresp, s_axil_rresp;
    wire [31:0] s_axil_rdata;

    wire [63:0] m_axi_awaddr, m_axi_araddr, m_axi_wstrb;
    wire [15:0] m_axi_awid, m_axi_arid;
    wire [7:0] m_axi_awlen, m_axi_arlen;
    wire [2:0] m_axi_awsize, m_axi_arsize;
    wire [1:0] m_axi_awburst, m_axi_arburst;
    wire [511:0] m_axi_wdata;
    wire m_axi_awvalid, m_axi_wvalid, m_axi_wlast, m_axi_arvalid, m_axi_rready, m_axi_bready;
    logic m_axi_awready, m_axi_wready, m_axi_arready, m_axi_bvalid, m_axi_rvalid;
    logic [511:0] m_axi_rdata;
    logic [1:0] m_axi_bresp, m_axi_rresp;
    wire [15:0] m_axi_bid = 0, m_axi_rid = 0;
    wire m_axi_rlast = 1;
    matrix_processor dut (.*);

    integer cycles = 0;
    task automatic tick;
        begin
            #5 clk = 1;
            #5 clk = 0;
            #1;
            cycles = cycles + 1;
            if (cycles > 10000) $fatal(1, "Processor timeout");
        end
    endtask

    task automatic write_reg(input [31:0] addr, data);
        begin
            s_axil_awaddr = addr;
            s_axil_wdata = data;
            s_axil_awvalid = 1;
            s_axil_wvalid = 1;
            if ({s_axil_awready,s_axil_wready} !== 2'b11) $fatal(1, "CSR write blocked");
            tick();
            s_axil_awvalid = 0;
            s_axil_wvalid = 0;
            while (!s_axil_bvalid) tick();
            if (s_axil_bresp !== 0) $fatal(1, "CSR write failed at %h", addr);
            tick();
        end
    endtask

    task automatic status(output [31:0] value);
        begin
            s_axil_arvalid = 1;
            while (!s_axil_arready) tick();
            tick();
            s_axil_arvalid = 0;
            while (!s_axil_rvalid) tick();
            if (s_axil_rresp !== 0) $fatal(1, "STATUS read failed");
            value = s_axil_rdata;
            tick();
        end
    endtask

    task automatic launch(input integer m,n,k, input [63:0] dest);
        begin
            write_reg('h08, A[31:0]);  write_reg('h0c, A[63:32]);
            write_reg('h10, B[31:0]);  write_reg('h14, B[63:32]);
            write_reg('h18, dest[31:0]); write_reg('h1c, dest[63:32]);
            write_reg('h20, m); write_reg('h24, n); write_reg('h28, k);
            write_reg(0, 1);
        end
    endtask

    task automatic check_busy;
        logic [31:0] value;
        begin
            status(value);
            if (value !== 'h09) $fatal(1, "Premature completion, STATUS=%h", value);
        end
    endtask

    task automatic finish_job(input [3:0] code);
        logic [31:0] value, expected;
        begin
            expected = code == 0 ? 'h0a : {24'b0, code, 4'hc};
            status(value);
            while (value == 'h09) status(value);
            if (value !== expected) $fatal(1, "STATUS=%h, expected %h", value, expected);
            status(value);
            if (value !== expected) $fatal(1, "Lost sticky completion");
            if ({m_axi_arvalid,m_axi_awvalid,m_axi_wvalid} !== 0)
                $fatal(1, "Unexpected DMA after completion");
        end
    endtask

    // Each lane and each address carries a distinct tag to detect packing errors.
    function automatic [511:0] tag(input [63:0] addr);
        integer i;
        for (i=0; i<8; i=i+1) tag[i*64 +: 64] = addr + i;
    endfunction

    task automatic dma_read(input [63:0] addr, input [511:0] data, input logic fail);
        begin
            while (!m_axi_arvalid) tick();
            repeat (3) begin
                if ({m_axi_arvalid,m_axi_araddr,m_axi_arid,m_axi_arlen,m_axi_arsize,
                     m_axi_arburst} !== {1'b1,addr,16'd0,8'd0,3'd6,2'b01})
                    $fatal(1, "AR mismatch, got %h expected %h", m_axi_araddr, addr);
                tick();
            end
            m_axi_arready = 1;
            tick();
            m_axi_arready = 0;
            repeat (3) tick();
            check_busy(); // Includes the fence read after the final write.
            m_axi_rdata = data;
            m_axi_rresp = fail ? 2'b10 : 2'b00;
            m_axi_rvalid = 1;
            while (!m_axi_rready) tick();
            tick();
            m_axi_rvalid = 0;
            m_axi_rdata = 'x;
        end
    endtask

    task automatic dma_write(input [63:0] addr, input [511:0] data, input logic fail);
        logic data_first;
        begin
            // Alternate which channel stalls, checking that the other is not replayed.
            data_first = addr[6];
            while (!(m_axi_awvalid && m_axi_wvalid)) tick();
            repeat (2) begin
                if ({m_axi_awvalid,m_axi_awaddr,m_axi_awid,m_axi_awlen,m_axi_awsize,
                     m_axi_awburst} !== {1'b1,addr,16'd0,8'd0,3'd6,2'b01})
                    $fatal(1, "AW mismatch, got %h expected %h", m_axi_awaddr, addr);
                if ({m_axi_wvalid,m_axi_wlast,m_axi_wstrb,m_axi_wdata} !== {{66{1'b1}},data})
                    $fatal(1, "Bad C tile payload at %h", addr);
                tick();
            end
            m_axi_wready = data_first;
            m_axi_awready = !data_first;
            tick();
            m_axi_wready = 0;
            m_axi_awready = 0;
            repeat (2) begin
                if ({m_axi_awvalid,m_axi_wvalid} !== {data_first,!data_first} ||
                    (data_first ? m_axi_awaddr !== addr : m_axi_wdata !== data))
                    $fatal(1, "Lost or repeated write channel at %h", addr);
                tick();
            end
            m_axi_wready = !data_first;
            m_axi_awready = data_first;
            tick();
            m_axi_wready = 0;
            m_axi_awready = 0;
            repeat (3) tick();
            check_busy();
            m_axi_bresp = fail ? 2'b10 : 2'b00;
            m_axi_bvalid = 1;
            while (!m_axi_bready) tick();
            tick();
            m_axi_bvalid = 0;
        end
    endtask

    // The mock returns first A, first B, last A, last B per output tile.
    task automatic run_job(input integer m,n,k, input logic fail_fence);
        integer mt, nt, kt, i, j, t;
        logic [63:0] a0, b0, dest;
        begin
            mt = (m+7)/8; nt = (n+7)/8; kt = (k+7)/8;
            launch(m,n,k,C);
            for (i=0; i<mt; i=i+1) begin
                for (j=0; j<nt; j=j+1) begin
                    a0 = A + 64*i*kt;
                    b0 = B + 64*j;
                    dest = C + 256*(i*nt+j);
                    for (t=0; t<kt; t=t+1) begin
                        dma_read(a0+64*t, tag(a0+64*t), 0);
                        dma_read(b0+64*t*nt, tag(b0+64*t*nt), 0);
                    end
                    dma_write(dest,     tag(a0), 0);
                    dma_write(dest+64,  tag(b0), 0);
                    dma_write(dest+128, tag(a0+64*(kt-1)), 0);
                    dma_write(dest+192, tag(b0+64*(kt-1)*nt), 0);
                end
            end
            dma_read(C+256*mt*nt-64, tag(b0+64*(kt-1)*nt), fail_fence);
            finish_job(fail_fence ? 5 : 0);
        end
    endtask

    initial begin
        clk = 0; rst = 1;
        s_axil_awvalid = 0; s_axil_wvalid = 0; s_axil_arvalid = 0;
        m_axi_awready = 0; m_axi_wready = 0; m_axi_arready = 0;
        m_axi_rvalid = 0; m_axi_bvalid = 0;
        tick();
        rst = 0;
        run_job(9,17,19,0);
        run_job(8,16,8,0);
        launch(0,1,1,C); finish_job(2);
        launch(1,1,4097,C); finish_job(2);
        launch(1,1,1,C+1); finish_job(3);
        launch(1,1,1,A); finish_job(4);
        launch(1,1,1,64'hffff_ffff_ffff_ffc0); finish_job(4);

        // Fail after staging a partial reduction. Retry without resetting the DUT.
        launch(1,1,19,C);
        dma_read(A, tag(A), 0);
        dma_read(B, tag(B), 0);
        dma_read(A+64, tag(A+64), 1);
        finish_job(5);
        run_job(1,1,1,0);
        launch(1,1,1,C);
        dma_read(A, tag(A), 0);
        dma_read(B, tag(B), 0);
        dma_write(C, tag(A), 1);
        finish_job(6);
        run_job(1,1,1,1);
        run_job(1,1,1,0);
        $display("PASS: matrix processor jobs, DMA stalls, fence, validation, faults and retries");
        $finish;
    end
endmodule

`default_nettype wire
