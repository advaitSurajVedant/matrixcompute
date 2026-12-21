`timescale 1ns/1ps
`default_nettype none

// Use +empty with the production shell. The normal run links a marker core.
module tb_matrix_processor #(
    parameter integer ELEM_BITS = 4
);
    localparam integer TILE_BITS = 16*16*ELEM_BITS;
    localparam integer TILE_BYTES = TILE_BITS/8;
    localparam integer INPUT_BEATS = TILE_BYTES/64;
    localparam [63:0] A = 64'h1_0000_1000, B = 64'h2_0000_2000, C = 64'h3_0000_3000;
    logic clk, rst;
    logic [31:0] s_axil_awaddr, s_axil_wdata;
    logic s_axil_awvalid, s_axil_wvalid, s_axil_arvalid;
    logic [31:0] s_axil_araddr;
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
    matrix_processor #(.ELEM_BITS(ELEM_BITS)) dut (.*);

    integer cycles = 0;
    task automatic tick;
        begin
            #5 clk = 1;
            #5 clk = 0;
            #1;
            cycles = cycles + 1;
            if (cycles > 150000) $fatal(1, "Processor timeout");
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

    task automatic read_reg(input [31:0] addr, output [31:0] value);
        begin
            s_axil_araddr = addr;
            s_axil_arvalid = 1;
            while (!s_axil_arready) tick();
            tick();
            s_axil_arvalid = 0;
            while (!s_axil_rvalid) tick();
            if (s_axil_rresp !== 0) $fatal(1, "CSR read failed at %h", addr);
            value = s_axil_rdata;
            tick();
        end
    endtask

    task automatic launch(input integer m,n,k, input [63:0] src, dest, input logic wide);
        begin
            write_reg('h08, src[31:0]); write_reg('h0c, src[63:32]);
            write_reg('h10, B[31:0]);  write_reg('h14, B[63:32]);
            write_reg('h18, dest[31:0]); write_reg('h1c, dest[63:32]);
            write_reg('h20, m); write_reg('h24, n); write_reg('h28, k);
            write_reg('h2c, wide);
            write_reg(0, 1);
        end
    endtask

    task automatic check_busy;
        logic [31:0] value;
        begin
            read_reg(4,value);
            if (value !== 'h09) $fatal(1, "Premature completion, STATUS=%h", value);
        end
    endtask

    task automatic finish_job(input [3:0] code);
        logic [31:0] value, expected;
        begin
            expected = code == 0 ? 'h0a : {24'b0, code, 4'hc};
            read_reg(4,value);
            while (value == 'h09) read_reg(4,value);
            if (value !== expected) $fatal(1, "STATUS=%h, expected %h", value, expected);
            read_reg(4,value);
            if (value !== expected) $fatal(1, "Lost sticky completion");
            if ({m_axi_arvalid,m_axi_awvalid,m_axi_wvalid} !== 0)
                $fatal(1, "Unexpected DMA after completion");
        end
    endtask

    // Vary the sign and magnitude of both nibbles. Include the address so
    // reordered beats and tiles are visible even at 64-bit addresses.
    function automatic [511:0] tag(input [63:0] addr);
        integer i;
        for (i=0; i<8; i=i+1)
            tag[i*64 +: 64] = (addr + i) ^ 64'h81f7_0eca_569b_43d2;
    endfunction

    function automatic [TILE_BITS-1:0] tile_tag(input [63:0] addr);
        integer b;
        for (b=0; b<INPUT_BEATS; b=b+1)
            tile_tag[b*512 +: 512] = tag(addr+64*b);
    endfunction

    // The mock echoes the first A tile of each reduction. Return 0 outside
    // logical C even though the injected A pattern fills all the padding.
    function automatic [TILE_BITS-1:0] cropped(input [63:0] addr, input integer rows, cols);
        integer r, c;
        begin
            cropped = tile_tag(addr);
            for (r=0; r<16; r=r+1)
                for (c=0; c<16; c=c+1)
                    if (r >= rows || c >= cols)
                        cropped[(16*r+c)*ELEM_BITS +: ELEM_BITS] = '0;
        end
    endfunction

    // A wide beat contains one row of 16 sign-extended elements, low lane first.
    function automatic [511:0] wide_row(input [TILE_BITS-1:0] tile_data, input integer row);
        integer col;
        logic signed [ELEM_BITS-1:0] lane;
        for (col=0; col<16; col=col+1) begin
            lane = tile_data[(16*row+col)*ELEM_BITS +: ELEM_BITS];
            wide_row[col*32 +: 32] = $signed(lane);
        end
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

    task automatic read_tile(input [63:0] addr);
        integer b;
        for (b=0; b<INPUT_BEATS; b=b+1)
            dma_read(addr+64*b, tag(addr+64*b), 0);
    endtask

    // Check every accepted operand pair even though the mock only echoes A.
    integer accepted, check_cols, check_depth;
    logic monitor_pairs;
    always @(posedge clk) begin : check_inputs
        integer tile_index, row, col, depth;
        if (monitor_pairs && dut.in_valid && dut.in_ready) begin
            tile_index = accepted / check_depth;
            row = tile_index / check_cols;
            col = tile_index % check_cols;
            depth = accepted % check_depth;
            if (dut.first_k !== (depth == 0) || dut.last_k !== (depth == check_depth-1) ||
                dut.a_tile !== tile_tag(A + TILE_BYTES*(row*check_depth + depth)) ||
                dut.b_tile !== tile_tag(B + TILE_BYTES*(depth*check_cols + col)))
                $fatal(1, "Wrong operand pair %0d at multiply boundary", accepted);
            accepted = accepted + 1;
        end
    end

    task automatic run_job(input integer m,n,k, input logic wide, fail_fence);
        integer mt, nt, kt, i, j, t, beat, output_beats;
        logic [63:0] a0, b0, dest;
        logic [TILE_BITS-1:0] result;
        logic [511:0] expected;
        begin
            mt = (m+15)/16; nt = (n+15)/16; kt = (k+15)/16;
            output_beats = wide ? 16 : INPUT_BEATS;
            accepted = 0;
            check_cols = nt;
            check_depth = kt;
            monitor_pairs = 1;
            launch(m,n,k,A,C,wide);
            for (i=0; i<mt; i=i+1) begin
                for (j=0; j<nt; j=j+1) begin
                    a0 = A + TILE_BYTES*i*kt;
                    b0 = B + TILE_BYTES*j;
                    dest = C + 64*output_beats*(i*nt+j);
                    for (t=0; t<kt; t=t+1) begin
                        read_tile(a0+TILE_BYTES*t);
                        read_tile(b0+TILE_BYTES*t*nt);
                    end
                    result = cropped(a0, m-16*i, n-16*j);
                    for (beat=0; beat<output_beats; beat=beat+1) begin
                        expected = wide ? wide_row(result, beat) : result[beat*512 +: 512];
                        dma_write(dest+64*beat, expected, 0);
                    end
                end
            end
            dma_read(C+64*output_beats*mt*nt-64, expected, fail_fence);
            finish_job(fail_fence ? 5 : 0);
            if (accepted != mt*nt*kt) $fatal(1, "Missing or duplicated multiply inputs");
            monitor_pairs = 0;
        end
    endtask

    initial begin : tests
        logic [31:0] value;
        logic [TILE_BITS-1:0] fault_tile;
        clk = 0; rst = 1; monitor_pairs = 0;
        s_axil_awvalid = 0; s_axil_wvalid = 0; s_axil_arvalid = 0;
        m_axi_awready = 0; m_axi_wready = 0; m_axi_arready = 0;
        m_axi_rvalid = 0; m_axi_bvalid = 0;
        tick();
        rst = 0;
        read_reg('h30,value);
        if (value !== {16'b0,8'd16,ELEM_BITS[7:0]}) $fatal(1, "Bad FORMAT %h", value);
        if ($test$plusargs("empty")) begin : empty_core
            launch(16,16,16,A,C,0);
            read_reg(4,value);
            if (value !== 'h14) $fatal(1, "Expected absent-core fault, got %h", value);
            repeat (20) begin
                if ({m_axi_arvalid,m_axi_awvalid,m_axi_wvalid} !== 0)
                    $fatal(1, "DMA attempted with absent multiplier");
                tick();
            end
            $display("PASS: empty multiply stage rejects START without DMA");
            $finish;
        end

        run_job(17,33,35,0,0);
        run_job(17,33,35,1,0);
        run_job(9,11,7,0,0);
        run_job(16,32,16,0,0);
        run_job(1,1,4097,1,0);
        launch(0,1,1,A,C,0); finish_job(2);
        launch(1,1,1,A,C+1,0); finish_job(3);
        launch(1,1,1,A,A,0); finish_job(4);
        launch(1,1,1,64'hffff_ffff_ffff_ffc0,C,0); finish_job(4);
        launch(1,1,1,A,64'hffff_ffff_ffff_ffc0,0); finish_job(4);
        launch(1,1,1,A,64'hffff_ffff_ffff_fe00,1); finish_job(4);

        // A 16-bit dimension register would truncate this K to zero. Stop
        // after the first read rather than simulating the entire matrix.
        launch(1,1,65536,A,C,0);
        dma_read(A, tag(A), 1);
        finish_job(5);

        // Reset with a pending pair before any output, then submit again.
        launch(4096,4096,4096,A,C,1);
        read_tile(A);
        read_tile(B);
        repeat (2) tick();
        rst = 1;
        tick();
        rst = 0;
        run_job(1,1,1,0,0);

        // Fail after staging a partial reduction. Retry without resetting the DUT.
        launch(1,1,19,A,C,0);
        read_tile(A);
        read_tile(B);
        dma_read(A+TILE_BYTES, tag(A+TILE_BYTES), 1);
        finish_job(5);
        run_job(1,1,1,1,0);
        launch(1,1,1,A,C,0);
        read_tile(A);
        read_tile(B);
        fault_tile = cropped(A,1,1);
        dma_write(C, fault_tile[511:0], 1);
        finish_job(6);
        run_job(1,1,1,0,1);
        run_job(1,1,1,0,0);
        $display("PASS: INT%0d processor, packed/wide, stalls, fence, validation and retries", ELEM_BITS);
        $finish;
    end
endmodule

`default_nettype wire
