`timescale 1ns/1ps
`default_nettype none

module tb_log8_tile;
    localparam integer P = 2;
    localparam integer MAX_N = 4096;
    logic clk, rst, start, in_valid;
    logic [$clog2(MAX_N+1)-1:0] n;
    logic [P*8-1:0] a_col, b_row;
    wire busy, error, in_ready, out_valid;
    wire [P*P*32-1:0] c_tile;

    log8_tile #(.P(P), .MAX_N(MAX_N)) dut (
        .clk(clk), .rst(rst), .start(start), .n(n), .busy(busy), .error(error),
        .in_valid(in_valid), .in_ready(in_ready), .a_col(a_col), .b_row(b_row),
        .out_valid(out_valid), .c_tile(c_tile)
    );

    // Drive only while clk is low. All checks see settled registered outputs.
    task automatic tick;
        begin
            #5;
            clk = 1'b1;
            #5;
            clk = 1'b0;
            #1;
        end
    endtask

    task automatic check_idle;
        begin
            if ({busy, error, in_ready, out_valid} !== 4'b0000)
                $fatal(1, "Expected idle at %0t, busy/error/ready/valid=%b",
                       $time, {busy, error, in_ready, out_valid});
        end
    endtask

    task automatic reject_length(input logic [12:0] length);
        begin
            start = 1'b1;
            n = length;
            tick();
            if ({busy, error, in_ready, out_valid} !== 4'b0100)
                $fatal(1, "Expected one-cycle error for n=%0d", length);
            start = 1'b0;
            tick();
            check_idle();
        end
    endtask

    task automatic begin_tile(input logic [12:0] length);
        begin
            // A decoy valid pair on the start edge must be ignored.
            n = length;
            start = 1'b1;
            in_valid = 1'b1;
            a_col = 16'hf0f0;
            b_row = 16'hf0f0;
            tick();
            start = 1'b0;
            in_valid = 1'b0;
            n = 13'd0;  // The DUT must use its latched length.
            if ({busy, error, in_ready, out_valid} !== 4'b1010)
                $fatal(1, "Tile failed to start for n=%0d", length);
        end
    endtask

    task automatic send_pair(input logic [15:0] av, input logic [15:0] bv);
        integer wait_cycles;
        begin
            a_col = av;
            b_row = bv;
            in_valid = 1'b1;
            #1;
            wait_cycles = 0;
            while (in_ready !== 1'b1) begin
                if (wait_cycles >= 16 || {busy, error, out_valid} !== 3'b100)
                    $fatal(1, "Tile terminated or stalled before handshake at %0t", $time);
                tick();
                wait_cycles = wait_cycles + 1;
            end
            tick();
            in_valid = 1'b0;
            if (error !== 1'b0) $fatal(1, "Unexpected error at %0t", $time);
        end
    endtask

    task automatic finish_tile(
        input integer c00, input integer c01, input integer c10, input integer c11
    );
        integer wait_cycles;
        begin
            wait_cycles = 0;
            while (out_valid !== 1'b1) begin
                if (wait_cycles >= 16 || {busy, error, in_ready} !== 3'b100)
                    $fatal(1, "Bad drain state or timeout at %0t", $time);
                tick();
                wait_cycles = wait_cycles + 1;
            end
            if ({busy, error, in_ready} !== 3'b000)
                $fatal(1, "Expected idle state with valid output at %0t", $time);
            if (c_tile !== {c11, c10, c01, c00})
                $fatal(1, "C=[%0d %0d / %0d %0d], expected [%0d %0d / %0d %0d]",
                       $signed(c_tile[31:0]), $signed(c_tile[63:32]),
                       $signed(c_tile[95:64]), $signed(c_tile[127:96]), c00, c01, c10, c11);
            tick();
            check_idle();
        end
    endtask

    initial begin
        clk = 1'b0;
        rst = 1'b1;
        start = 1'b0;
        n = 13'd0;
        in_valid = 1'b0;
        a_col = 16'h0000;
        b_row = 16'h0000;
        tick();
        rst = 1'b0;
        check_idle();
        reject_length(13'd0);
        reject_length(13'd4097);

        // Reset with products in flight, then watch for stale completions.
        begin_tile(13'd2);
        send_pair(16'hf0f0, 16'hf0f0);
        send_pair(16'hf0f0, 16'hf0f0);
        rst = 1'b1;
        tick();
        rst = 1'b0;
        check_idle();
        repeat (6) begin
            tick();
            check_idle();
        end

        // A = [[1,2],[4,-2]], B = [[2,-1],[4,8]].
        begin_tile(13'd2);
        send_pair(16'h2000, 16'h8010);
        send_pair(16'h9010, 16'h3020);
        finish_tile(10, 15, 0, -20);

        // [-10,0]^T times [10,-10]. The log code for 10 is 53.
        // Quantized 10 * 10 rounds to 99, and 0x7f is the zero sentinel.
        begin_tile(13'd1);
        send_pair(16'h7fb5, 16'hb535);
        finish_tile(-99, 99, 0, 0);

        // Repeat the 2x2 case with a long bubble and one extra outer product.
        begin_tile(13'd3);
        send_pair(16'h2000, 16'h8010);
        a_col = 16'hf0f0;
        b_row = 16'hf0f0;
        repeat (6) begin
            tick();
            if ({busy, error, out_valid} !== 3'b100)
                $fatal(1, "Bubble incorrectly advanced or terminated the tile");
        end
        send_pair(16'h9010, 16'h3020);
        send_pair(16'h10b0, 16'ha000);  // [-8,2]^T times [1,-4]
        finish_tile(2, 47, 2, -28);

        // The maximum length needs 13 bits. Each pair contributes
        // [[16384,128],[-128,-1]], exercising wide, signed accumulation.
        begin_tile(13'd4096);
        repeat (4096) send_pair(16'h00f0, 16'h80f0);
        finish_tile(67108864, 524288, -524288, -4096);
        $display("PASS: tile n=1,2,3,4096, invalid lengths, reset, bubbles and signed row-major output");
        $finish;
    end
endmodule

`default_nettype wire
