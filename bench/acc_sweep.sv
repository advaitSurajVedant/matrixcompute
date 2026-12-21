`timescale 1ns/1ps
`default_nettype none

// Isolated registered W4A8 digit reconstruction and accumulation. The caller
// aligns retire and clear with the previous clock's magnitude, like the tag.
module acc_sweep #(parameter integer WIDTH=32, FOLD=0, INPUT_CLEAR=0) (
    input wire clk, retire, clear, high, negative, zero,
    input wire [6:0] magnitude, output wire signed [31:0] result
);
    logic signed [WIDTH-1:0] sum;
    assign result = {{(32-WIDTH){sum[WIDTH-1]}}, sum};
    if (FOLD) begin : integrated
        logic [10:0] term;
        logic subtract;
        always_ff @(posedge clk) begin
            term <= high ? {magnitude, 4'd0} : {4'd0, magnitude};
            subtract <= negative && !zero;
            if (zero) term <= 0;
        end
        wire [WIDTH-1:0] extended = {{(WIDTH-11){1'b0}}, term};
        wire [WIDTH-1:0] prior = clear ? 0 : sum;
        always_ff @(posedge clk)
            if (retire)
                sum <= prior + (extended ^ {WIDTH{subtract}}) + subtract;
    end else begin : separate
        wire signed [7:0] absolute = {1'b0, magnitude};
        wire signed [7:0] product = zero ? 8'sd0 : (negative ? -absolute : absolute);
        logic signed [11:0] term;
        always_ff @(posedge clk) begin
            term <= high ? product <<< 4 : product;
            if (retire) begin
                if (INPUT_CLEAR) sum <= (clear ? 0 : sum) + term;
                else sum <= clear ? term : sum + term;
            end
        end
    end
endmodule

`ifndef SYNTHESIS
module tb_acc;
    logic clk=0, retire=0, clear=0, high, negative, zero;
    logic [6:0] magnitude;
    wire signed [31:0] a, b, c;
    acc_sweep original(.result(a), .*);
    acc_sweep #(.FOLD(1)) candidate(.result(b), .*);
    acc_sweep #(.INPUT_CLEAR(1)) early(.result(c), .*);
    integer i, expected, previous;
    initial begin
        for (i=0; i<=1024; i=i+1) begin
            {zero,negative,high,magnitude} = i[9:0];
            clear = i%31 == 1;
            retire = i != 0 && i%37 != 0;
            if (retire) expected = (clear ? 0 : expected) + previous;
            previous = zero ? 0 : magnitude * (high ? 16 : 1) * (negative ? -1 : 1);
            #5 clk = 1;
            #1;
            if (i != 0 && (a !== expected || b !== expected || c !== expected))
                $fatal(1, "step %0d separate=%0d integrated=%0d early=%0d expected=%0d", i,a,b,c,expected);
            #4 clk = 0;
        end
        $display("PASS digit accumulator");
    end
endmodule
`endif
`default_nettype wire
