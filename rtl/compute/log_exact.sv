`timescale 1ns/1ps
`default_nettype none

// Add two five-fractional-bit log codes, then decode the signed digit product.
// For magnitudes 1 through 8, each reachable sum maps to exactly one product.
module log_exact (
    input  wire clk,
    input  wire [6:0] a_log, b_log,
    input  wire negative, zero,
    input  wire [1:0] part,
    output logic signed [31:0] term
);
    logic [7:0] sum;
    logic negate, suppress;
    logic [1:0] digits;

    always_ff @(posedge clk) begin
        sum      <= {1'b0, a_log} + {1'b0, b_log};
        negate   <= negative;
        suppress <= zero;
        digits   <= part;
    end

    wire [6:0] magnitude;
    matrix_exp5 decode (.addr(sum), .data(magnitude));
    wire signed [7:0] absolute = {1'b0, magnitude};
    wire signed [7:0] product = suppress ? 8'sd0 : (negate ? -absolute : absolute);
    wire signed [31:0] extended = {{24{product[7]}}, product};

    // Each high digit contributes a factor of 16 before the accumulator adds the terms.
    always_ff @(posedge clk) begin
        case (digits)
            2'b00:   term <= extended;
            2'b11:   term <= extended <<< 8;
            default: term <= extended <<< 4;
        endcase
    end
endmodule

`default_nettype wire
