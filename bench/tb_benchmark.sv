`timescale 1ns/1ps
`default_nettype none

// Replay the same padded A/B pairs for each core. The Python reference
// checks every returned C lane and uses the measured cycle count for throughput.
module tb_benchmark #(
    parameter integer CORE = 0,
    parameter integer ROWS = 16,
    parameter integer A_BITS = 8,
    parameter integer B_BITS = 4
);
    logic clk = 0, rst = 1;
    logic in_valid = 0, out_ready = 0;
    logic first_k, last_k;
    logic [4:0] valid_k;
    logic [256*A_BITS-1:0] a_tile;
    logic [256*B_BITS-1:0] b_tile;
    wire present, in_ready, out_valid;
    wire [8191:0] c_tile;

    always #5 clk = !clk;

    matrix_multiply #(
        .CORE(CORE), .ROWS(ROWS), .A_BITS(A_BITS), .B_BITS(B_BITS)
    ) dut (
        .clk(clk), .rst(rst), .present(present), .wide_out(1'b1), .shift(5'd0),
        .in_valid(in_valid), .in_ready(in_ready), .a_tile(a_tile), .b_tile(b_tile),
        .valid_rows(5'd16), .first_k(first_k), .last_k(last_k), .valid_k(valid_k),
        .out_valid(out_valid), .out_ready(out_ready), .c_tile(c_tile)
    );

    integer stim, results, pairs, fields;
    integer cycles = 0, idle = 0;
    always @(posedge clk) begin
        if (rst || (in_ready && in_valid) || (out_ready && out_valid))
            idle <= 0;
        else if (idle == 4096)
            $fatal(1, "No handshake for 4096 clocks");
        else
            idle <= idle + 1;
    end

    initial begin
        stim = $fopen("tiles.txt", "r");
        results = $fopen("results.txt", "w");
        if (!stim || !results || !$value$plusargs("pairs=%d", pairs))
            $fatal(1, "Missing tiles, results file or pair count");

        repeat (3) @(posedge clk);
        @(negedge clk);
        rst = 0;
        if (present !== 1'b1) $fatal(1, "Core missing");

        // No input bubbles or output stalls. Count both handshake edges.
        repeat (pairs) begin
            fields = $fscanf(stim, "%d %d %d %h %h", first_k, last_k, valid_k, a_tile, b_tile);
            if (fields != 5) $fatal(1, "Malformed input");
            in_valid = 1;
            do begin
                @(posedge clk);
                cycles = cycles + 1;
                if (out_valid !== 1'b0) $fatal(1, "Premature result");
            end while (in_ready !== 1'b1);
            @(negedge clk);
            in_valid = 0;

            if (last_k) begin
                out_ready = 1;
                do begin
                    @(posedge clk);
                    cycles = cycles + 1;
                end while (out_valid !== 1'b1);
                if (^c_tile === 1'bx) $fatal(1, "X or Z in output tile");
                $display("  C tile retired after %0d cumulative clocks", cycles);
                $fflush();
                $fdisplay(results, "%0d %h", cycles, c_tile);
                @(negedge clk);
                out_ready = 0;
            end
        end

        if (out_valid !== 1'b0 || !last_k) $fatal(1, "Incomplete output handshake");
        $fclose(stim);
        $fclose(results);
        $finish;
    end
endmodule

`default_nettype wire
