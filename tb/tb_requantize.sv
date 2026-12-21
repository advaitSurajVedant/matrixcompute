`timescale 1ns/1ps
`default_nettype none

// Check the signed converter against 64-bit magnitude division. Try both
// sides of every representable rounding tie near or inside either clamp.
module tb_requantize;
    logic signed [31:0] value;
    logic [4:0] shift;
    wire signed [3:0] result4;
    wire signed [7:0] result8;
    requantize #(.BITS(4)) narrow (.value(value), .shift(shift), .result(result4));
    requantize #(.BITS(8)) wide   (.value(value), .shift(shift), .result(result8));

    localparam signed [63:0] LO = -64'sd2147483648, HI = 64'sd2147483647;
    integer checked;
    task automatic check(input longint x, input integer s);
        longint unit_size, magnitude, rounded, want4, want8;
        begin
            if (x >= LO && x <= HI) begin
                value = x[31:0];
                shift = s[4:0];
                unit_size = 64'sd1 <<< s;
                magnitude = x < 0 ? -x : x;
                rounded = magnitude / unit_size;
                if (2 * (magnitude % unit_size) >= unit_size) rounded = rounded + 1;
                if (x < 0) rounded = -rounded;
                want4 = rounded < -8 ? -8 : rounded > 7 ? 7 : rounded;
                want8 = rounded < -128 ? -128 : rounded > 127 ? 127 : rounded;
                #1;
                if (result4 !== want4 || result8 !== want8)
                    $fatal(1, "x=%0d shift=%0d got=%0d,%0d expected=%0d,%0d",
                           x, s, result4, result8, want4, want8);
                checked = checked + 1;
            end
        end
    endtask

    longint step_size, midpoint;
    initial begin
        checked = 0;
        for (integer s = 0; s <= 31; s = s+1) begin
            check(LO, s);
            check(HI, s);
            check(LO+1, s);
            check(HI-1, s);
            // Exact and near cancellation of equal, opposite contributions.
            for (integer delta = -1; delta <= 1; delta = delta+1)
                check(64'sd1048576 + (-64'sd1048576 + delta), s);
            step_size = 64'sd1 <<< s;
            for (integer n = 0; n <= 129; n = n+1) begin
                midpoint = n * step_size + step_size / 2;
                for (integer d = -1; d <= 1; d = d+1) begin
                    check(midpoint + d, s);
                    check(-(midpoint + d), s);
                end
            end
        end
        $display("PASS requantize widths=4,8 shifts=0..31 cases=%0d", checked);
        $finish;
    end
endmodule

`default_nettype wire
