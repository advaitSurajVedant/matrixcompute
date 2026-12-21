`timescale 1ns/1ps
`default_nettype none

// Seven fractional log bits. WIDTH is the signed product width.
module log_direct #(
    parameter integer WIDTH = 12
) (
    input  wire clk,
    input  wire [9:0] a_log, b_log,
    input  wire negative, zero,
    output logic signed [31:0] term
);
    localparam integer TOP = WIDTH - 2;
    logic [10:0] sum;
    logic neg1, neg2, zero1, zero2;

    always_ff @(posedge clk) begin
        sum   <= {1'b0, a_log} + {1'b0, b_log};
        neg1  <= negative;
        zero1 <= zero;
    end

    wire [14:0] fraction;
    matrix_exp7 decode (.addr(sum[6:0]), .data(fraction));
    logic [TOP:0] mantissa;
    logic [3:0] shift;

    always_ff @(posedge clk) begin
        mantissa <= fraction[14 -: TOP+1];
        shift    <= TOP[3:0] - sum[10:7];
        neg2     <= neg1;
        zero2    <= zero1;
    end

    // Add a guard bit to round and apply the two's-complement sign in one adder.
    wire [WIDTH-1:0] scaled = {mantissa, 1'b0} >> shift;
    wire [WIDTH-1:0] whole = {1'b0, scaled[WIDTH-1:1]};
    wire increment = scaled[0] ^ neg2;
    wire [WIDTH-1:0] product = (whole ^ {WIDTH{neg2}}) + {{(WIDTH-1){1'b0}}, increment};

    always_ff @(posedge clk)
        term <= zero2 ? 32'sd0 : {{(32-WIDTH){product[WIDTH-1]}}, product};
endmodule

`default_nettype wire
