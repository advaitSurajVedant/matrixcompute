`timescale 1ns/1ps
`default_nettype none

// Bridge complete 16x16 tiles to the pipelined outer-product array.
// Issue each K slice, accumulate retiring terms by their tags, then return
// one C tile. Accepting C frees the accumulator for the next reduction.
module matrix_multiply #(
    parameter integer A_BITS = 8, B_BITS = 4, CORE = 0, ROWS = 16,
    parameter integer CONVERTERS = 16
) (
    input  wire clk, rst,
    output wire present,
    input  wire wide_out,
    input  wire [4:0] shift,
    input  wire in_valid,
    output wire in_ready,
    input  wire [256*A_BITS-1:0] a_tile,
    input  wire [256*B_BITS-1:0] b_tile,
    input  wire first_k, last_k,
    input  wire [4:0] valid_k, valid_rows,
    output wire out_valid,
    input  wire out_ready,
    output wire [8191:0] c_tile
);
    if (ROWS < 1 || ROWS > 16 || 16 % ROWS != 0) begin : invalid_shape
        initial $fatal(1, "ROWS must divide 16");
    end

    assign present = 1'b1;
    wire issue, retire;
    wire [ROWS*A_BITS-1:0] a_col;
    wire [16*B_BITS-1:0] b_row;
    wire [1:0] part;
    wire [5:0] issue_tag, retire_tag;
    wire [ROWS*16*32-1:0] terms;
    wire [8191:0] sums;
    logic wide;
    logic [4:0] scale_shift;

    always_ff @(posedge clk) begin
        if (in_valid && in_ready && first_k) begin
            wide <= wide_out;
            scale_shift <= shift;
        end
    end

    tile_issue #(.A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE), .ROWS(ROWS)) schedule (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ready(in_ready),
        .a_tile(a_tile), .b_tile(b_tile), .first_k(first_k), .last_k(last_k),
        .valid_k(valid_k), .valid_rows(valid_rows), .consumed(out_valid && out_ready),
        .issue(issue), .a_col(a_col), .b_row(b_row), .part(part), .tag(issue_tag)
    );
    matrix_array #(.A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE), .ROWS(ROWS)) array (
        .clk(clk), .rst(rst), .in_valid(issue), .a_col(a_col), .b_row(b_row),
        .part(part), .tag_in(issue_tag), .out_valid(retire), .tag_out(retire_tag),
        .terms(terms)
    );
    accumulator #(.ROWS(ROWS)) reduce (
        .clk(clk), .rst(rst), .retire(retire), .tag(retire_tag),
        .terms(terms), .sums(sums)
    );
    tile_result #(.A_BITS(A_BITS), .CONVERTERS(CONVERTERS)) result (
        .clk(clk), .rst(rst), .complete(retire && retire_tag[4]),
        .wide_out(wide), .shift(scale_shift), .sums(sums),
        .out_valid(out_valid), .out_ready(out_ready), .c_tile(c_tile)
    );
endmodule

`default_nettype wire
