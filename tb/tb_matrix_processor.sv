`timescale 1ns/1ps
`default_nettype none

// Stand in for the CPU and a stalling AXI memory. Check every transfer,
// including the final read fence, against independent matrix arithmetic.
module tb_matrix_processor #(
    parameter integer A_BITS = 8,
    parameter integer B_BITS = 4,
    parameter integer CORE = 0,
    parameter integer ROWS = 16
);
    localparam integer A_BYTES = 32*A_BITS;
    localparam integer B_BYTES = 32*B_BITS;
    localparam integer MAX_K = 32'h7fff_ffff >> (A_BITS+B_BITS-2);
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
    matrix_processor #(
        .A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE), .ROWS(ROWS)
    ) dut (.*);

    // +profile removes memory stalls and counts every BUSY edge, from the
    // scheduler sampling START through the register bank sampling DONE.
    logic profile;
    integer busy_clocks, issue_clocks, first_issue, first_result, reads, writes;
    always @(posedge clk) begin
        if (profile && dut.busy) begin
            if (dut.start) begin
                busy_clocks = 0;
                issue_clocks = 0;
                first_result = 0;
                reads = 0;
                writes = 0;
            end
            busy_clocks = busy_clocks + 1;
            if (dut.multiply.issue) begin
                if (issue_clocks == 0) first_issue = busy_clocks;
                issue_clocks = issue_clocks + 1;
            end
            if (dut.out_valid && dut.out_ready && first_result == 0)
                first_result = busy_clocks;
            if (m_axi_arvalid && m_axi_arready) reads = reads + 1;
            if (m_axi_wvalid && m_axi_wready) writes = writes + 1;
        end
    end

    integer cycles = 0;
    task automatic tick;
        begin
            #5 clk = 1;
            #5 clk = 0;
            #1;
            cycles = cycles + 1;
            if (cycles > 30000) $fatal(1, "Processor timeout");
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

    task automatic launch(input integer m,n,k, input [63:0] src, dest, input [5:0] flags);
        begin
            write_reg('h08, src[31:0]); write_reg('h0c, src[63:32]);
            write_reg('h10, B[31:0]);  write_reg('h14, B[63:32]);
            write_reg('h18, dest[31:0]); write_reg('h1c, dest[63:32]);
            write_reg('h20, m); write_reg('h24, n); write_reg('h28, k);
            write_reg('h2c, flags);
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

    // +demo uses the same 2x3 times 3x2 example as the F2 SDK client.
    logic demo;
    logic signed [31:0] demo_c [0:3];
    // Padding deliberately contains data. Only the logical K values may contribute.
    function automatic [511:0] tag(input [63:0] addr);
        integer i;
        reg [31:0] word;
        begin
            for (i=0; i<16; i=i+1) begin
                word = ((addr[31:0] >> 2) + i + addr[63:32]) * 32'h9e37_79b1;
                tag[32*i +: 32] = word ^ (word >> 16);
            end
            if (addr == A) tag[7:0] = 8'h01;
            if (addr == B) tag[15:0] = B_BITS == 4 ? 16'h50f1 : 16'hff01;
            if (demo) begin
                tag = 0;
                if (addr == A) begin
                    tag[0   +: 24] = 24'h03_fe_01;
                    tag[128 +: 24] = 24'h06_fb_04;
                end
                if (addr == B) begin
                    tag[0   +: 8] = 8'he1;
                    tag[64  +: 8] = 8'h43;
                    tag[128 +: 8] = 8'ha5;
                end
            end
        end
    endfunction

    function automatic [2047:0] tile_data(input [63:0] addr);
        integer b;
        for (b=0; b<4; b=b+1)
            tile_data[b*512 +: 512] = tag(addr+64*b);
    endfunction

    function automatic integer product(input integer x, y);
        integer qx, qy, mag;
        begin
            if (CORE != 1 || x == 0 || y == 0)
                product = x*y;
            else begin
                qx = $rtoi(0.5 + 128.0*$ln(x < 0 ? -x : x)/$ln(2.0));
                qy = $rtoi(0.5 + 128.0*$ln(y < 0 ? -y : y)/$ln(2.0));
                mag = $rtoi(0.5 + $exp((qx+qy)*$ln(2.0)/128.0));
                product = (x < 0) != (y < 0) ? -mag : mag;
            end
        end
    endfunction

    task automatic accumulate(input [63:0] a_ptr, b_ptr, input integer count,
                              inout [8191:0] sums);
        logic [2047:0] a_data, b_data;
        integer i, j, p, x, y, sum;
        begin
            a_data = tile_data(a_ptr);
            b_data = tile_data(b_ptr);
            for (i=0; i<16; i=i+1)
                for (j=0; j<16; j=j+1) begin
                    sum = $signed(sums[(16*i+j)*32 +: 32]);
                    for (p=0; p<count; p=p+1) begin
                        x = $signed(a_data[(16*i+p)*A_BITS +: A_BITS]);
                        y = $signed(b_data[(16*p+j)*B_BITS +: B_BITS]);
                        sum = sum + product(x,y);
                    end
                    sums[(16*i+j)*32 +: 32] = sum;
                end
        end
    endtask

    function automatic [A_BITS-1:0] narrow(input integer x, shift);
        integer limit, v;
        real divisor;
        begin
            limit = 1 << (A_BITS-1);
            divisor = 2.0 ** shift;
            v = $rtoi(x/divisor + (x < 0 ? -0.5 : 0.5));
            if (v >= limit) v = limit-1;
            if (v < -limit) v = -limit;
            narrow = v;
        end
    endfunction

    function automatic [8191:0] pack_c(input [8191:0] sums, input integer rows, cols,
                                       input logic wide, input integer shift);
        integer lane, v;
        begin
            pack_c = 0;
            for (lane=0; lane<256; lane=lane+1)
                if (lane/16 < rows && lane%16 < cols) begin
                    v = $signed(sums[lane*32 +: 32]);
                    if (wide) pack_c[lane*32 +: 32] = v;
                    else pack_c[lane*A_BITS +: A_BITS] = narrow(v,shift);
                end
        end
    endfunction

    task automatic dma_read(input [63:0] addr, input [511:0] data, input logic fail);
        begin
            while (!m_axi_arvalid) tick();
            repeat (profile ? 1 : 3) begin
                if ({m_axi_arvalid,m_axi_araddr,m_axi_arid,m_axi_arlen,m_axi_arsize,
                     m_axi_arburst} !== {1'b1,addr,16'd0,8'd0,3'd6,2'b01})
                    $fatal(1, "AR mismatch, got %h expected %h", m_axi_araddr, addr);
                if (!profile) tick();
            end
            m_axi_arready = 1;
            tick();
            m_axi_arready = 0;
            if (!profile) begin
                repeat (3) tick();
                check_busy(); // Includes the fence read after the final write.
            end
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
            repeat (profile ? 1 : 2) begin
                if ({m_axi_awvalid,m_axi_awaddr,m_axi_awid,m_axi_awlen,m_axi_awsize,
                     m_axi_awburst} !== {1'b1,addr,16'd0,8'd0,3'd6,2'b01})
                    $fatal(1, "AW mismatch, got %h expected %h", m_axi_awaddr, addr);
                if ({m_axi_wvalid,m_axi_wlast,m_axi_wstrb,m_axi_wdata} !== {{66{1'b1}},data})
                    $fatal(1, "C[%h] got %h, expected %h", addr, m_axi_wdata, data);
                if (!profile) tick();
            end
            if (demo && (addr == C || addr == C + 64)) begin
                demo_c[addr[6]*2]   = m_axi_wdata[31:0];
                demo_c[addr[6]*2+1] = m_axi_wdata[63:32];
            end
            m_axi_wready = profile || data_first;
            m_axi_awready = profile || !data_first;
            tick();
            m_axi_wready = 0;
            m_axi_awready = 0;
            if (!profile) begin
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
            end
            m_axi_bresp = fail ? 2'b10 : 2'b00;
            m_axi_bvalid = 1;
            while (!m_axi_bready) tick();
            tick();
            m_axi_bvalid = 0;
        end
    endtask

    task automatic read_tile(input [63:0] addr, input integer nbytes);
        integer b;
        for (b=0; b<nbytes; b=b+64)
            dma_read(addr+b, tag(addr+b), 0);
    endtask

    integer accepted, check_cols, check_depth;
    logic monitor_pairs;
    always @(posedge clk) begin : check_inputs
        integer tile_index, row, col, depth;
        logic [256*A_BITS-1:0] a_ref;
        logic [256*B_BITS-1:0] b_ref;
        if (monitor_pairs && dut.in_valid && dut.in_ready) begin
            tile_index = accepted / check_depth;
            row = tile_index / check_cols;
            col = tile_index % check_cols;
            depth = accepted % check_depth;
            a_ref = tile_data(A + A_BYTES*(row*check_depth + depth));
            b_ref = tile_data(B + B_BYTES*(depth*check_cols + col));
            if (dut.first_k !== (depth == 0) || dut.last_k !== (depth == check_depth-1) ||
                dut.a_tile !== a_ref || dut.b_tile !== b_ref)
                $fatal(1, "Wrong operand pair %0d at multiply boundary", accepted);
            accepted = accepted + 1;
        end
    end

    task automatic run_job(input integer m,n,k, input logic wide,
                           input [4:0] shift, input logic fail_fence);
        integer mt, nt, kt, i, j, t, beat, output_beats, valid;
        logic [63:0] a_ptr, b_ptr, dest;
        logic [8191:0] sums, result;
        logic [511:0] expected;
        begin
            $display("Job %0dx%0d x %0dx%0d, wide=%0d shift=%0d at clock %0d",m,k,k,n,wide,shift,cycles);
            $fflush();
            mt = (m+15)/16; nt = (n+15)/16; kt = (k+15)/16;
            output_beats = wide ? 16 : A_BYTES/64;
            accepted = 0;
            check_cols = nt;
            check_depth = kt;
            monitor_pairs = 1;
            launch(m,n,k,A,C,{shift,wide});
            for (i=0; i<mt; i=i+1) begin
                for (j=0; j<nt; j=j+1) begin
                    dest = C + 64*output_beats*(i*nt+j);
                    sums = 0;
                    for (t=0; t<kt; t=t+1) begin
                        a_ptr = A + A_BYTES*(i*kt+t);
                        b_ptr = B + B_BYTES*(t*nt+j);
                        read_tile(a_ptr,A_BYTES);
                        read_tile(b_ptr,B_BYTES);
                        valid = k-16*t < 16 ? k-16*t : 16;
                        accumulate(a_ptr,b_ptr,valid,sums);
                    end
                    result = pack_c(sums, m-16*i, n-16*j, wide, shift);
                    for (beat=0; beat<output_beats; beat=beat+1) begin
                        expected = result[beat*512 +: 512];
                        dma_write(dest+64*beat, expected, 0);
                    end
                end
            end
            dma_read(C+64*output_beats*mt*nt-64, expected, fail_fence);
            finish_job(fail_fence ? 5 : 0);
            if (accepted != mt*nt*kt) $fatal(1, "Missing or duplicated multiply inputs");
            if (profile) begin
                if (reads != accepted*(A_BYTES+B_BYTES)/64 + 1 || writes != mt*nt*output_beats)
                    $fatal(1, "Incorrect transfer count including fence");
                $display("  busy=%0d issue=%0d (%0.1f%%) first_issue=%0d first_result=%0d reads=%0d writes=%0d",
                         busy_clocks, issue_clocks, 100.0*issue_clocks/busy_clocks,
                         first_issue, first_result, reads, writes);
            end
            monitor_pairs = 0;
        end
    endtask

    initial begin : tests
        logic [31:0] value;
        logic [8191:0] fault_tile;
        demo = $test$plusargs("demo");
        profile = $test$plusargs("profile");
        clk = 0; rst = 1; monitor_pairs = 0;
        s_axil_awvalid = 0; s_axil_wvalid = 0; s_axil_arvalid = 0;
        m_axi_awready = 0; m_axi_wready = 0; m_axi_arready = 0;
        m_axi_rvalid = 0; m_axi_bvalid = 0;
        tick();
        rst = 0;
        read_reg('h30,value);
        if (value !== {CORE[7:0],B_BITS[7:0],8'd16,A_BITS[7:0]})
            $fatal(1, "Bad FORMAT %h", value);

        if (profile) begin
            run_job(16,16,64,1,0,0);
            run_job(16,16,64,0,4,0);
            run_job(17,33,35,1,0,0);
            $finish;
        end
        if (demo) begin
            if (A_BITS != 8 || B_BITS != 4) $fatal(1, "Demo needs W4A8");
            $display("A = [[1, -2, 3], [4, -5, 6]]");
            $display("B = [[1, -2], [3, 4], [5, -6]]");
            run_job(2,2,3,1,0,0);
            $display("C = [[%0d, %0d], [%0d, %0d]]", demo_c[0], demo_c[1], demo_c[2], demo_c[3]);
            if (demo_c[0] !== 10 || demo_c[1] !== -28 ||
                demo_c[2] !== 19 || demo_c[3] !== -64) $fatal(1, "Demo mismatch");
            $finish;
        end
        run_job(17,33,35,0,4,0);
        run_job(17,33,35,1,0,0);
        run_job(9,11,7,0,0,0);
        run_job(16,32,16,0,31,0);
        run_job(1,2,1,0,1,0); // Both signs at 0.5 must round away from zero
        launch(1,1,MAX_K+1,A,C,1); finish_job(7);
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
        read_tile(A,A_BYTES);
        read_tile(B,B_BYTES);
        repeat (2) tick();
        rst = 1;
        tick();
        rst = 0;
        run_job(1,1,1,0,0,0);

        // Fail after staging a partial reduction. Retry without resetting the DUT.
        launch(1,1,19,A,C,0);
        read_tile(A,A_BYTES);
        read_tile(B,B_BYTES);
        dma_read(A+A_BYTES, tag(A+A_BYTES), 1);
        finish_job(5);
        run_job(1,1,1,1,0,0);
        launch(1,1,1,A,C,0);
        read_tile(A,A_BYTES);
        read_tile(B,B_BYTES);
        fault_tile = 0;
        accumulate(A,B,1,fault_tile);
        fault_tile = pack_c(fault_tile,1,1,0,0);
        dma_write(C, fault_tile[511:0], 1);
        finish_job(6);
        run_job(1,1,1,0,0,1);
        run_job(1,1,1,0,0,0);
        $display("PASS: processor A%0d B%0d core=%0d rows=%0d cycles=%0d",
                 A_BITS,B_BITS,CORE,ROWS,cycles);
        $finish;
    end
endmodule

`default_nettype wire
