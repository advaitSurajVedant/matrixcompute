`timescale 1ns/1ps
`default_nettype none

// Stand in for the CPU and a stalling AXI memory. Check every transfer,
// including the final read fence, against independent matrix arithmetic.
module tb_matrix_processor #(
    parameter integer A_BITS = 8,
    parameter integer B_BITS = 4,
    parameter integer CORE = 0,
    parameter integer ROWS = 16,
    parameter integer A_PANEL = 0, INPUT_DEPTH = 8, OUTPUT_DEPTH = 1,
    parameter integer MAX_READ_OUTSTANDING = 16, MAX_WRITE_OUTSTANDING = 24,
    parameter integer CONVERTERS = 16
);
    localparam integer A_BYTES = 32*A_BITS;
    localparam integer B_BYTES = 32*B_BITS;
    localparam integer MAX_K = 32'h7fff_ffff >> (A_BITS+B_BITS-2);
    localparam [63:0] BASE_A = 64'h1_0000_1000, B = 64'h2_0000_2000, BASE_C = 64'h3_0000_3000;
    logic [63:0] A, C;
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
    wire m_axi_awready, m_axi_wready, m_axi_arready;
    logic m_axi_bvalid, m_axi_rvalid;
    logic [511:0] m_axi_rdata;
    logic [1:0] m_axi_bresp, m_axi_rresp;
    wire [15:0] m_axi_bid = 0;
    logic [15:0] m_axi_rid;
    logic [15:0] read_id [0:511];
    logic m_axi_rlast;
    matrix_processor #(
        .A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE), .ROWS(ROWS), .CONVERTERS(CONVERTERS),
        .A_PANEL(A_PANEL), .INPUT_DEPTH(INPUT_DEPTH), .OUTPUT_DEPTH(OUTPUT_DEPTH),
        .MAX_READ_OUTSTANDING(MAX_READ_OUTSTANDING), .MAX_WRITE_OUTSTANDING(MAX_WRITE_OUTSTANDING)
    ) dut (.*);

    logic profile, trace_enabled;
    integer read_delay, write_delay, read_gap, write_gap;
    integer output_wait, handoffs, between_tiles, last_result, ar_count, peak_input, peak_output;

    // Ordered AXI memory. Keep independent address, data and response queues so
    // prefetch can continue during writes and either half of a write can stall.
    logic [63:0] read_addr [0:511];
    logic read_last [0:511], write_last [0:511], expected_last [0:511];
    logic [511:0] expected_out [0:511];
    integer requested, addressed, reads, writes, aw_count, w_count, b_count;
    integer inflight, peak_reads, peak_writes, checked_w, output_beats;
    integer check_cols, check_depth, pair_count, accepted;
    integer busy_clocks, issue_clocks, first_issue, first_result, starved, overlap;
    integer fail_read, fail_write, bad_last, tail_k;
    logic monitor_pairs, cross_fault, late_fault;
    integer resume_write, beats_per_c;
    logic delay_aw, delay_w;

    integer cycles = 0, command_start = 0;
    task automatic tick;
        begin
            #5 clk = 1;
            #5 clk = 0;
            #1;
            cycles = cycles + 1;
            if (cycles - command_start > 30000)
                $fatal(1, "Command timeout at %0d AR beats=%0d R=%0d AW=%0d W=%0d B=%0d issue=%0d pair=%b result=%b/%b",
                       cycles, requested, reads, aw_count, writes, b_count, issue_clocks,
                       dut.pair_valid, dut.out_valid, dut.out_ready);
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
            command_start = cycles;
            check_cols = (n+15)/16;
            check_depth = (k+15)/16;
            tail_k = k - 16*(check_depth-1);
            pair_count = ((m+15)/16)*check_cols*check_depth;
            beats_per_c = flags[0] ? 16 : A_BYTES/64;
            output_beats = ((m+15)/16)*check_cols*beats_per_c;
            write_reg('h08, src[31:0]); write_reg('h0c, src[63:32]);
            write_reg('h10, B[31:0]);  write_reg('h14, B[63:32]);
            write_reg('h18, dest[31:0]); write_reg('h1c, dest[63:32]);
            write_reg('h20, m); write_reg('h24, n); write_reg('h28, k);
            write_reg('h2c, flags);
            write_reg(0, 1);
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
            if ((code == 2 || code == 3 || code == 4 || code == 7) &&
                dma_seen)
                $fatal(1, "DMA on rejected descriptor, fault %0d", code);
            if (reads != requested || writes != addressed || aw_count != b_count ||
                m_axi_rvalid || m_axi_bvalid) $fatal(1, "Outstanding transfers at completion");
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
                // The same logical operands are used when a burst straddles a page.
                word = (((addr[31:0] + (addr < B ? BASE_A[31:0]-A[31:0] : 0)) >> 2) + i + addr[63:32]) * 32'h9e37_79b1;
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

    `include "tb/processor_memory.svh"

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
                dut.valid_k !== (depth == check_depth-1 ? tail_k : 16) ||
                dut.a_tile !== a_ref || dut.b_tile !== b_ref)
                $fatal(1, "Wrong operand pair %0d at multiply boundary", accepted);
            accepted = accepted + 1;
        end
    end

    task automatic run_job(input integer m,n,k, input logic wide,
                           input [4:0] shift, input logic fail_fence);
        integer read_beats, mt, nt, kt, i, j, t, beat, beats_per_tile, valid;
        logic [63:0] a_ptr, b_ptr;
        logic [8191:0] sums, result;
        begin
            $display("Job %0dx%0d x %0dx%0d, wide=%0d shift=%0d at clock %0d",m,k,k,n,wide,shift,cycles);
            $fflush();
            if (m <= 0 || n <= 0 || k <= 0 || m > 2048 || n > 2048 || k > 2048)
                $fatal(1, "Invalid processor bench dimensions");
            mt = (m+15)/16; nt = (n+15)/16; kt = (k+15)/16;
            beats_per_tile = wide ? 16 : A_BYTES/64;
            if (mt*nt*beats_per_tile > 512 || mt*nt*kt*((A_BYTES+B_BYTES)/64)+1 > 512)
                $fatal(1, "Job exceeds 512-beat testbench queues");
            // Build the entire expected result before allowing independent reads and writes.
            for (i=0; i<mt; i=i+1) begin
                for (j=0; j<nt; j=j+1) begin
                    sums = 0;
                    for (t=0; t<kt; t=t+1) begin
                        a_ptr = A + A_BYTES*(i*kt+t);
                        b_ptr = B + B_BYTES*(t*nt+j);
                        valid = k-16*t < 16 ? k-16*t : 16;
                        accumulate(a_ptr,b_ptr,valid,sums);
                    end
                    result = pack_c(sums, m-16*i, n-16*j, wide, shift);
                    for (beat=0; beat<beats_per_tile; beat=beat+1)
                        expected_out[(i*nt+j)*beats_per_tile + beat] = result[beat*512 +: 512];
                end
            end
            accepted = 0;
            monitor_pairs = 1;
            read_beats = mt*kt*((A_PANEL && kt <= 4 ? 1 : nt)*A_BYTES+nt*B_BYTES)/64;
            fail_read = fail_fence ? read_beats : -1;
            launch(m,n,k,A,C,{shift,wide});
            finish_job(fail_fence ? 5 : 0);
            monitor_pairs = 0;
            if (accepted != pair_count) $fatal(1, "Missing or duplicated multiply inputs");
            if (releases != mt*nt || fence_ok !== !fail_fence)
                $fatal(1, "Incorrect C release count or readback status");
            if (reads != read_beats + 1 || writes != output_beats)
                $fatal(1, "Incorrect transfer count including fence");
            if (peak_reads > MAX_READ_OUTSTANDING || peak_writes > MAX_WRITE_OUTSTANDING)
                $fatal(1, "Exceeded outstanding transaction limits");
            if (profile) begin
                $display("  busy=%0d issue=%0d (%0.1f%%) first_issue=%0d first_result=%0d reads=%0d writes=%0d",
                         busy_clocks, issue_clocks, 100.0*issue_clocks/busy_clocks,
                         first_issue, first_result, reads, writes);
                $display("  peak_ar=%0d peak_aw=%0d input_wait=%0d output_wait=%0d write_issue_overlap=%0d",
                         peak_reads, peak_writes, starved, output_wait, overlap);
                $display("  handoffs=%0d", handoffs);
                $display("  ar=%0d aw=%0d between_tiles=%0d last_result=%0d peak_input=%0d peak_output=%0d",
                         ar_count, aw_count, between_tiles, last_result, peak_input, peak_output);
            end
        end
    endtask

    initial begin : tests
        logic [31:0] value;
        logic [8191:0] fault_tile;
        integer m, k, n;
        A = $test$plusargs("split_a") ? BASE_A - 64 : BASE_A;
        C = $test$plusargs("split_c") ? BASE_C - 64 : BASE_C;
        demo = $test$plusargs("demo");
        profile = $test$plusargs("profile");
        trace_enabled = profile && $test$plusargs("trace");
        if (!$value$plusargs("read_delay=%d", read_delay)) read_delay = 0;
        if (!$value$plusargs("write_delay=%d", write_delay)) write_delay = 0;
        if (!$value$plusargs("read_gap=%d", read_gap)) read_gap = 0;
        if (!$value$plusargs("write_gap=%d", write_gap)) write_gap = 0;
        delay_aw = 0; delay_w = 0;
        clk = 0; rst = 1; monitor_pairs = 0; cross_fault = 0; late_fault = 0;
        s_axil_awvalid = 0; s_axil_wvalid = 0; s_axil_arvalid = 0;
        fail_read = -1; fail_write = -1; bad_last = -1;
        tick();
        rst = 0;
        read_reg('h30,value);
        if (value !== {CORE[7:0],B_BITS[7:0],8'd16,A_BITS[7:0]})
            $fatal(1, "Bad FORMAT %h", value);

        if (profile) begin
            $display("Extra response clocks per burst: read=%0d write=%0d", read_delay, write_delay);
            if (trace_enabled) $display("  cycle,AR,R,pair,issue,capture,AW,W,B,release,fence_req");
            if ($value$plusargs("m=%d", m)) begin
                if (!$value$plusargs("k=%d", k) || !$value$plusargs("n=%d", n))
                    $fatal(1, "Supply m, k and n together");
                run_job(m,n,k,!$test$plusargs("packed"),4,0);
                $finish;
            end
            run_job(16,16,64,1,0,0);
            run_job(16,16,64,0,4,0);
            run_job(16,32,64,1,0,0);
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
        // Reset the processor and memory model together during a live reduction.
        launch(16,16,64,A,C,1);
        while (!dut.multiply.issue) tick();
        repeat (3) tick();
        rst = 1;
        tick();
        rst = 0;
        read_reg(4,value);
        if (value !== 8 || dut.out_valid || m_axi_arvalid || m_axi_awvalid || m_axi_wvalid)
            $fatal(1, "Stale status or DMA after active reset");
        run_job(17,33,35,0,4,0);
        run_job(17,33,35,1,0,0);
        run_job(9,11,7,0,0,0);
        run_job(16,32,16,0,31,0);
        run_job(1,2,1,0,1,0); // Both signs at 0.5 must round away from zero
        launch(1,1,MAX_K+1,A,C,1); finish_job(7);
        launch(1,1,32'hffff_ffff,A,C,1); finish_job(7);
        launch(0,1,1,A,C,0); finish_job(2);
        launch(1,1,1,A,C+1,0); finish_job(3);
        launch(1,1,1,A,A,0); finish_job(4);
        launch(1,1,1,64'hffff_ffff_ffff_ffc0,C,0); finish_job(4);
        launch(1,1,1,A,64'hffff_ffff_ffff_ffc0,0); finish_job(4);
        launch(1,1,1,A,64'hffff_ffff_ffff_fe00,1); finish_job(4);

        // A 16-bit dimension register would truncate this K to zero. Stop
        // after the first read rather than simulating the entire matrix.
        fail_read = 0;
        launch(1,1,65536,A,C,0);
        finish_job(5);
        fail_read = -1;

        // Reset with reads outstanding after at least one complete pair.
        launch(4096,4096,4096,A,C,1);
        while (reads < (A_BYTES+B_BYTES)/64) tick();
        repeat (2) tick();
        rst = 1;
        tick();
        rst = 0;
        run_job(1,1,1,0,0,0);

        // Fault on the first A beat of the second K block, then retry.
        fail_read = (A_BYTES+B_BYTES)/64;
        launch(1,1,19,A,C,0);
        finish_job(5);
        run_job(1,1,1,1,0,0);

        // Corrupt RLAST on an intermediate beat but still return all ARLEN+1 beats.
        bad_last = 0;
        launch(1,1,19,A,C,0);
        finish_job(5);
        bad_last = -1;
        run_job(1,1,1,0,0,0);

        // The second pair faults while the first result's W channel is stalled.
        // The issued burst must finish unchanged, without starting C1.
        fault_tile = 0;
        accumulate(A,B,1,fault_tile);
        for (integer i=0; i<16; i=i+1)
            expected_out[i] = fault_tile[i*512 +: 512];
        cross_fault = 1;
        fail_read = (A_BYTES+B_BYTES)/64;
        launch(16,32,1,A,C,1);
        finish_job(5);
        if (resume_write < 0 || writes == 0 || writes > 16 || addressed > 16)
            $fatal(1, "Failed to isolate and drain the stalled C0 write");
        cross_fault = 0;
        run_job(16,32,1,1,0,0);
        if (OUTPUT_DEPTH == 1 && ROWS == 16 && INPUT_DEPTH >= 2 &&
            MAX_READ_OUTSTANDING >= 4 && output_wait == 0)
            $fatal(1, "Expected a stalled result behind a wide C tile");

        // Return the first packed tile's error while the next write stalls.
        // Both issued tiles must drain and a third must never launch.
        if (MAX_WRITE_OUTSTANDING >= 2) begin
            run_job(16,48,1,0,0,0);
            late_fault = 1;
            fail_write = 0;
            launch(16,48,1,A,C,0);
            finish_job(6);
            if (resume_write < 0 || aw_count != 2 || writes != 2*A_BYTES/64)
                $fatal(1, "Late error did not drain exactly two tiles");
            late_fault = 0;
            fail_write = -1;
            run_job(16,48,1,0,0,0);
        end

        fault_tile = 0;
        accumulate(A,B,1,fault_tile);
        fault_tile = pack_c(fault_tile,1,1,0,0);
        for (integer i=0; i<A_BYTES/64; i=i+1)
            expected_out[i] = fault_tile[i*512 +: 512];
        fail_write = 0;
        launch(1,1,1,A,C,0);
        finish_job(6);
        fail_write = -1;
        run_job(1,1,1,1,0,0);

        // Reuse the wide result above. Fail the first B with the second burst
        // already started, then verify that a fresh command still succeeds.
        fail_write = 0;
        launch(1,1,1,A,C,1);
        finish_job(6);
        fail_write = -1;
        run_job(1,1,1,1,0,0);
        run_job(1,1,1,0,0,1);
        run_job(1,1,1,0,0,0);

        // Adjacent jobs change both base halves and format. Split the first
        // burst across 4 KiB and carry into the next high address word.
        C = 64'h4_ffff_ffc0;
        delay_aw = 1;
        run_job(1,33,1,1,0,0);
        if (OUTPUT_DEPTH == 1 && replacements == 0)
            $fatal(1, "No simultaneous output release and replacement");
        delay_aw = 0;
        C = 64'h7_0000_1fc0;
        delay_w = 1;
        run_job(17,19,3,0,2,0);
        delay_w = 0;
        $display("PASS: processor A%0d B%0d core=%0d rows=%0d cycles=%0d",
                 A_BITS,B_BITS,CORE,ROWS,cycles);
        $finish;
    end
endmodule

`default_nettype wire
