`timescale 1ns/1ps
`default_nettype none

// Two banks. The loader reserves a free bank before requesting A and
// publishes it only after B arrives. The reader sees complete pairs.
module matrix_inputs #(
    parameter integer ELEM_BITS = 4
) (
    input  wire         clk, rst,
    output wire         space,
    input  wire         put_a, put_b,
    input  wire [511:0] data,
    input  wire [1:0]   beat,
    input  wire         is_first, is_last,

    output wire         in_valid,
    input  wire         in_ready,
    output wire [256*ELEM_BITS-1:0] a_tile, b_tile,
    output wire         first_k, last_k
);
    logic [256*ELEM_BITS-1:0] a [0:1], b [0:1];
    logic [1:0] flags [0:1];
    logic [1:0] full;
    logic wr, rd;

    assign space = !full[wr];
    assign in_valid = full[rd];
    assign a_tile = a[rd];
    assign b_tile = b[rd];
    assign {first_k, last_k} = flags[rd];

    always_ff @(posedge clk) begin
        if (rst) begin
            full <= 0;
            wr <= 0;
            rd <= 0;
        end else begin
            if (put_a) a[wr][beat*512 +: 512] <= data;
            if (put_b) b[wr][beat*512 +: 512] <= data;
            if (put_b && beat == ELEM_BITS/2 - 1) begin
                flags[wr] <= {is_first, is_last};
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
