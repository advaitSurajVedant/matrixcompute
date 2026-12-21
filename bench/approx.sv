`timescale 1ns/1ps
`default_nettype none

// Mitchell logarithm. The leading one gives the exponent and all bits below
// it are used directly as the fractional log. Zero has its own sideband.
module mitchell_log(input wire [7:0] addr, output logic [9:0] data);
    always_comb begin
        data = 0;
        for (integer i = 0; i < 8; i = i + 1)
            if (addr[i]) data = {i[2:0], 7'b0} | ((addr << (7-i)) & 7'h7f);
    end
endmodule

module mitchell_exp(input wire [6:0] addr, output wire [14:0] data);
    assign data = {1'b1, addr, 7'd0};
endmodule

// Linear interpolation between adjacent round(16384 * 2^(i/8)) endpoints.
// Each segment stores its initial value and rise. The low nibble gives the
// position in sixteenths, requiring a 4x12 coefficient product per lane.
module segment_exp(input wire [6:0] addr, output wire [14:0] data);
    logic [14:0] base;
    logic [11:0] rise;
    always_comb begin
        case (addr[6:4])
            0: {base,rise} = {15'd16384,12'd1483};
            1: {base,rise} = {15'd17867,12'd1617};
            2: {base,rise} = {15'd19484,12'd1763};
            3: {base,rise} = {15'd21247,12'd1923};
            4: {base,rise} = {15'd23170,12'd2098};
            5: {base,rise} = {15'd25268,12'd2286};
            6: {base,rise} = {15'd27554,12'd2494};
            7: {base,rise} = {15'd30048,12'd2720};
        endcase
    end
    wire [15:0] offset = rise * addr[3:0];
    assign data = base + offset[15:4];
endmodule
`default_nettype wire
