// Independent mathematical check using unsigned quotient and guard.
// Magnitude 2^31 for INT_MIN is representable. The first discarded bit
// determines whether the remainder is at least half a unit.
module requantize_spec #(parameter integer BITS=8) (
    input wire signed [31:0] value, input wire [4:0] shift, output wire mismatch
);
    localparam [31:0] LIMIT = 32'd1 << (BITS-32'sd1);
    wire [31:0] magnitude = value[31] ? -value : value;
    wire [32:0] guarded = {magnitude, 1'b0} >> shift;
    wire [31:0] rounded = guarded[32:1] + {31'b0, guarded[0]};
    wire [31:0] clamped = value[31] ?
        (rounded >= LIMIT ? -LIMIT : -rounded) :
        (rounded >= LIMIT ? LIMIT - 32'd1 : rounded);
    wire [BITS-1:0] result;
    requantize #(.BITS(BITS)) dut(value, shift, result);
    assign mismatch = result != clamped[BITS-1:0];
endmodule
