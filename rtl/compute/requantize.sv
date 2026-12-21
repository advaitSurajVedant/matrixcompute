`timescale 1ns/1ps
`default_nettype none

// Convert one INT32 dot product to a signed output element. Round half
// magnitudes away from zero before clamping to the destination range.
module requantize #(parameter integer BITS = 8) (
    input  wire signed [31:0] value,
    input  wire [4:0] shift,
    output wire [BITS-1:0] result
);
    localparam integer LIMIT = 1 << (BITS-1);
    wire [31:0] magnitude = value[31] ? -value : value;
    wire [31:0] bias = (32'd1 << shift) >> 1;
    wire [31:0] rounded = (magnitude + bias) >> shift;
    wire [31:0] clipped = value[31] ?
        (rounded >= LIMIT ? -LIMIT : -rounded) :
        (rounded >= LIMIT ? LIMIT-1 : rounded);
    assign result = clipped[BITS-1:0];
endmodule

`default_nettype wire
