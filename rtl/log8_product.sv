`timescale 1ns/1ps
`default_nettype none

// One multiplier lane. Inputs are ALREADY encoded. No dot-product reduction.
// Byte format: {negative, q[6:0]}, q = round(16*log2(abs(x))) for nonzero
// signed INT8 x. q = 0..112 means magnitude 2^(q/16). Codes 113..127
// decode to zero. The encoder uses 8'h7f for zero. 8'h00 means +1.
//
// Three rising-edge stages: sum, lookup, reconstruct. A valid pair sampled
// on edge t produces valid product just after edge t+2. Bubbles are allowed.
// There is no backpressure. rst is synchronous, active high. Ignore data
// when out_valid is low. Throughput target: one pair per clock per lane.
module log8_product (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire [7:0]         a_log,
    input  wire [7:0]         b_log,
    output logic              out_valid,
    output logic signed [15:0] product
);
    // Floor is intentional. With the reachable exponents this preserves
    // the first discarded (rounding) bit without double rounding.
    function automatic [14:0] exp2_q14(input logic [3:0] f);
        begin
            case (f)
                4'h0: exp2_q14 = 15'd16384;
                4'h1: exp2_q14 = 15'd17109;
                4'h2: exp2_q14 = 15'd17866;
                4'h3: exp2_q14 = 15'd18657;
                4'h4: exp2_q14 = 15'd19483;
                4'h5: exp2_q14 = 15'd20346;
                4'h6: exp2_q14 = 15'd21247;
                4'h7: exp2_q14 = 15'd22188;
                4'h8: exp2_q14 = 15'd23170;
                4'h9: exp2_q14 = 15'd24196;
                4'ha: exp2_q14 = 15'd25267;
                4'hb: exp2_q14 = 15'd26386;
                4'hc: exp2_q14 = 15'd27554;
                4'hd: exp2_q14 = 15'd28774;
                4'he: exp2_q14 = 15'd30048;
                4'hf: exp2_q14 = 15'd31378;
                default: exp2_q14 = 15'd0;
            endcase
        end
    endfunction

    logic v1, v2, neg1, neg2, zero1, zero2;
    logic [7:0]  log_sum;
    logic [3:0]  shift2;
    logic [14:0] mant2;

    // Keep one extra bit after the shift for round-to-nearest, ties away
    // from zero. The appended 0 handles a shift of zero at exponent 14.
    wire [15:0] shifted = {mant2, 1'b0} >> shift2;
    wire [15:0] whole   = {1'b0, shifted[15:1]};
    wire        guard_bit = shifted[0];

    // Fused rounding and sign with one incrementer.
    // Positive: whole + guard. Negative: ~whole + (1 - guard).
    wire [15:0] flipped = whole ^ {16{neg2}};
    wire [15:0] signed_bits = flipped + {15'd0, (guard_bit ^ neg2)};

    always_ff @(posedge clk) begin
        if (rst) begin
            v1        <= 1'b0;
            v2        <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            v1        <= in_valid;
            v2        <= v1;
            out_valid <= v2;
        end

        // 1. Sign and zero travel alongside the unsigned 8-bit sum.
        // Even 112+112 fits. Unused codes are squashed by zero2.
        log_sum <= {1'b0, a_log[6:0]} + {1'b0, b_log[6:0]};
        neg1    <= a_log[7] ^ b_log[7];
        zero1   <= (a_log[6:0] > 7'd112) || (b_log[6:0] > 7'd112);

        // 2. For q = 16*E + F, form floor(2^14 * 2^(F/16)).
        // Valid operands guarantee E <= 14.
        mant2   <= exp2_q14(log_sum[3:0]);
        shift2  <= 4'd14 - log_sum[7:4];
        neg2    <= neg1;
        zero2   <= zero1;

        // 3. Convert to a rounded, two's-complement integer.
        product <= zero2 ? 16'sd0 : $signed(signed_bits);
    end
endmodule

// Optional front end. If a matrix element will be reused, place this at
// the tile input or pre-encode offline instead of duplicating it in every PE.
module int8_to_log8 (
    input  wire signed [7:0] x,
    output wire        [7:0] encoded
);
    // Treat the two's-complement magnitude as unsigned so -128 maps to 128.
    wire [7:0] magnitude = x[7] ? (~x[7:0] + 8'd1) : x[7:0];
    function automatic [6:0] log_magnitude(input logic [7:0] m);
        begin
            case (m)
                8'd1: log_magnitude = 7'd0;
                8'd2: log_magnitude = 7'd16;
                8'd3: log_magnitude = 7'd25;
                8'd4: log_magnitude = 7'd32;
                8'd5: log_magnitude = 7'd37;
                8'd6: log_magnitude = 7'd41;
                8'd7: log_magnitude = 7'd45;
                8'd8: log_magnitude = 7'd48;
                8'd9: log_magnitude = 7'd51;
                8'd10: log_magnitude = 7'd53;
                8'd11: log_magnitude = 7'd55;
                8'd12: log_magnitude = 7'd57;
                8'd13: log_magnitude = 7'd59;
                8'd14: log_magnitude = 7'd61;
                8'd15: log_magnitude = 7'd63;
                8'd16: log_magnitude = 7'd64;
                8'd17: log_magnitude = 7'd65;
                8'd18: log_magnitude = 7'd67;
                8'd19: log_magnitude = 7'd68;
                8'd20: log_magnitude = 7'd69;
                8'd21: log_magnitude = 7'd70;
                8'd22: log_magnitude = 7'd71;
                8'd23: log_magnitude = 7'd72;
                8'd24: log_magnitude = 7'd73;
                8'd25: log_magnitude = 7'd74;
                8'd26: log_magnitude = 7'd75;
                8'd27: log_magnitude = 7'd76;
                8'd28: log_magnitude = 7'd77;
                8'd29: log_magnitude = 7'd78;
                8'd30, 8'd31: log_magnitude = 7'd79;
                8'd32: log_magnitude = 7'd80;
                8'd33, 8'd34: log_magnitude = 7'd81;
                8'd35: log_magnitude = 7'd82;
                8'd36, 8'd37: log_magnitude = 7'd83;
                8'd38: log_magnitude = 7'd84;
                8'd39, 8'd40: log_magnitude = 7'd85;
                8'd41, 8'd42: log_magnitude = 7'd86;
                8'd43, 8'd44: log_magnitude = 7'd87;
                8'd45, 8'd46: log_magnitude = 7'd88;
                8'd47, 8'd48: log_magnitude = 7'd89;
                8'd49, 8'd50: log_magnitude = 7'd90;
                8'd51, 8'd52: log_magnitude = 7'd91;
                8'd53, 8'd54: log_magnitude = 7'd92;
                8'd55, 8'd56, 8'd57: log_magnitude = 7'd93;
                8'd58, 8'd59: log_magnitude = 7'd94;
                8'd60, 8'd61, 8'd62: log_magnitude = 7'd95;
                8'd63, 8'd64, 8'd65: log_magnitude = 7'd96;
                8'd66, 8'd67, 8'd68: log_magnitude = 7'd97;
                8'd69, 8'd70, 8'd71: log_magnitude = 7'd98;
                8'd72, 8'd73, 8'd74: log_magnitude = 7'd99;
                8'd75, 8'd76, 8'd77: log_magnitude = 7'd100;
                8'd78, 8'd79, 8'd80, 8'd81: log_magnitude = 7'd101;
                8'd82, 8'd83, 8'd84: log_magnitude = 7'd102;
                8'd85, 8'd86, 8'd87, 8'd88: log_magnitude = 7'd103;
                8'd89, 8'd90, 8'd91, 8'd92: log_magnitude = 7'd104;
                8'd93, 8'd94, 8'd95, 8'd96: log_magnitude = 7'd105;
                8'd97, 8'd98, 8'd99, 8'd100: log_magnitude = 7'd106;
                8'd101, 8'd102, 8'd103, 8'd104, 8'd105: log_magnitude = 7'd107;
                8'd106, 8'd107, 8'd108, 8'd109: log_magnitude = 7'd108;
                8'd110, 8'd111, 8'd112, 8'd113, 8'd114: log_magnitude = 7'd109;
                8'd115, 8'd116, 8'd117, 8'd118, 8'd119: log_magnitude = 7'd110;
                8'd120, 8'd121, 8'd122, 8'd123, 8'd124, 8'd125: log_magnitude = 7'd111;
                8'd126, 8'd127, 8'd128: log_magnitude = 7'd112;
                default: log_magnitude = 7'd127;
            endcase
        end
    endfunction
    assign encoded = {x[7], log_magnitude(magnitude)};
endmodule

// Standalone INT8 -> approximate INT16 multiplier for testing.
// The extra input register adds one cycle versus pre-encoded log8_product.
// A pair sampled at edge t is returned just after edge t+3.
module int8_log_product (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [7:0]  a,
    input  wire signed [7:0]  b,
    output wire               out_valid,
    output wire signed [15:0] product
);
    wire [7:0] encoded_a, encoded_b;
    logic [7:0] a_log, b_log;
    logic encoded_valid;
    int8_to_log8 enc_a (.x(a), .encoded(encoded_a));
    int8_to_log8 enc_b (.x(b), .encoded(encoded_b));
    always_ff @(posedge clk) begin
        a_log <= encoded_a;
        b_log <= encoded_b;
        encoded_valid <= in_valid && !rst;
    end
    log8_product mul (
        .clk(clk), .rst(rst), .in_valid(encoded_valid),
        .a_log(a_log), .b_log(b_log), .out_valid(out_valid), .product(product)
    );
endmodule

`default_nettype wire
