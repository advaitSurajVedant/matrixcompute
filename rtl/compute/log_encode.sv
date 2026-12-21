`timescale 1ns/1ps
`default_nettype none

// Each encoder feeds a complete row or column.
module log_encode #(
    parameter integer BITS = 8,
    parameter integer DIRECT = 0
) (
    input  wire clk,
    input  wire [BITS-1:0] value,
    input  wire high,
    output logic [9:0] q,
    output logic negative, zero
);
    if (DIRECT) begin : whole_operand
        wire [BITS-1:0] magnitude = value[BITS-1] ? -value : value;
        wire [9:0] encoded;
        matrix_log7 lookup (.addr({{(8-BITS){1'b0}}, magnitude}), .data(encoded));

        always_ff @(posedge clk) begin
            q        <= encoded;
            negative <= value[BITS-1];
            zero     <= value == 0;
        end
    end else begin : signed_digit
        // value = 16*hi + lo, with lo in [-8,7] and hi in [-8,8].
        wire signed [4:0] lo = {value[3], value[3:0]};
        wire signed [4:0] digit;
        if (BITS == 8) begin : split
            wire signed [4:0] hi = {value[7], value[7:4]} + {4'd0, value[3]};
            assign digit = high ? hi : lo;
        end else begin : single
            assign digit = lo;
        end

        wire [3:0] magnitude = digit[4] ? -digit[3:0] : digit[3:0];
        wire [6:0] encoded;
        matrix_log5 lookup (.addr(magnitude), .data(encoded));

        always_ff @(posedge clk) begin
            q        <= {3'b0, encoded};
            negative <= digit[4];
            zero     <= digit == 0;
        end
    end
endmodule

`default_nettype wire
