`timescale 1ns/1ps
`default_nettype none

// Two-entry FIFO between memory and compute. Write A then B into one bank
// while the other can be consumed. Capture the K tail and reduction flags
// with each pair because the scheduler can advance ahead of the array.
module matrix_inputs #(
    parameter integer A_BITS = 8, B_BITS = 4
) (
    input  wire         clk, rst,
    output wire         space,
    input  wire         put_a, put_b,
    input  wire [511:0] data,
    input  wire [1:0]   beat,
    input  wire         is_first, is_last,
    input  wire [4:0]   k_count,

    output wire         in_valid,
    input  wire         in_ready,
    output wire [256*A_BITS-1:0] a_tile,
    output wire [256*B_BITS-1:0] b_tile,
    output wire [4:0]   valid_k,
    output wire         first_k, last_k
);
    // Each W4A8 bank holds 256 B of A, 128 B of B and seven metadata bits.
    // tile_issue copies the pair on in_valid && in_ready, freeing this bank.
    logic [256*A_BITS-1:0] a [0:1];
    logic [256*B_BITS-1:0] b [0:1];
    logic [6:0] flags [0:1];
    logic [1:0] full;
    logic wr, rd;

    assign space = !full[wr];
    assign in_valid = full[rd];
    assign a_tile = a[rd];
    assign b_tile = b[rd];
    assign {first_k, last_k, valid_k} = flags[rd];

    always_ff @(posedge clk) begin
        if (rst) begin
            full <= 0;
            wr <= 0;
            rd <= 0;
        end else begin
            if (put_a) a[wr][beat*512 +: 512] <= data;
            if (put_b) b[wr][beat*512 +: 512] <= data;
            if (put_b && beat == B_BITS/2 - 1) begin
                flags[wr] <= {is_first, is_last, k_count};
                full[wr] <= 1;
                wr <= !wr;
            end
            if (in_valid && in_ready) begin
                full[rd] <= 0;
                rd <= !rd;
            end
        end
    end
endmodule

`default_nettype wire
