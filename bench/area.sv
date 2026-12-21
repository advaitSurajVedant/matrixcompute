`timescale 1ns/1ps
`default_nettype none

// Standalone signed multiplier with the same output register as matrix_array.
module area_mul #(parameter integer A_BITS=8) (
    input wire clk, input wire signed [A_BITS-1:0] a,
    input wire signed [3:0] b, output logic signed [A_BITS+3:0] product
);
    always_ff @(posedge clk)
        product <= a * b;
endmodule

// Isolate the W4A8 last stage of log_direct, including zero and sign handling.
module area_round (
    input wire clk, input wire [10:0] mantissa, input wire [3:0] shift,
    input wire negative, zero, output logic [11:0] product
);
    wire [11:0] scaled = {mantissa, 1'b0} >> shift;
    wire [11:0] whole = {1'b0, scaled[11:1]};
    always_ff @(posedge clk)
        product <= zero ? 12'd0 : (whole ^ {12{negative}}) + (scaled[0] ^ negative);
endmodule

// One accumulator with separate clear and write enables.
module area_acc #(parameter integer LEGACY_CLEAR=0) (
    input wire clk, retire, clear, input wire [31:0] term,
    output logic [31:0] sum
);
    always_ff @(posedge clk)
        if (retire) begin
            if (LEGACY_CLEAR)
                sum <= clear ? term : sum + term;
            else
                sum <= (clear ? 32'd0 : sum) + term;
        end
endmodule

// One row (or one PE after flattening). A single shared activation encoder,
// independent weights, and an accumulator per column. Both part bits are live
// to match the standalone array, before tile_issue constrains the W4A8 schedule.
module area_row #(parameter integer CORE=0, COLS=16, LEGACY_CLEAR=0) (
    input wire clk, rst, issue, clear, input wire [1:0] part,
    input wire [7:0] a, input wire [COLS*4-1:0] b,
    output wire [COLS*32-1:0] sums
);
    wire [511:0] terms;
    wire [5:0] tag;
    wire retire;
    matrix_array #(.ROWS(1), .CORE(CORE)) array (
        .clk(clk), .rst(rst), .in_valid(issue), .part(part),
        .a_col(a), .b_row({{(64-COLS*4){1'b0}}, b}), .tag_in({clear, 5'b0}),
        .out_valid(retire), .tag_out(tag), .terms(terms)
    );
    for (genvar j=0; j<COLS; j=j+1) begin : cols
        area_acc #(.LEGACY_CLEAR(LEGACY_CLEAR)) acc(.clk(clk), .retire(!rst && retire), .clear(tag[5]),
                     .term(terms[j*32 +:32]), .sum(sums[j*32 +:32]));
    end
endmodule

`default_nettype wire
