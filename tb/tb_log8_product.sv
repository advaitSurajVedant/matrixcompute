`timescale 1ns/1ps
`default_nettype none

// Run both paths in parallel. The same input bytes represent raw log codes
// on one path and signed INT8 values on the other. No external vector files.
module tb_log8_product;
    logic clk, rst, in_valid;
    logic [7:0] a, b;
    wire [7:0] a_encoded;
    wire raw_valid, int_valid;
    wire signed [15:0] raw_out, int_out;

    log8_product raw_dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .a_log(a), .b_log(b),
        .out_valid(raw_valid), .product(raw_out)
    );
    int8_log_product int_dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .a(a), .b(b),
        .out_valid(int_valid), .product(int_out)
    );
    int8_to_log8 encoder_dut (.x(a), .encoded(a_encoded));

    // Independent real arithmetic, with no tables or RTL shift constants.
    function automatic [7:0] encode_ref(input logic [7:0] x);
        integer mag;
        begin
            mag = $signed({{24{x[7]}}, x});
            if (mag < 0) mag = -mag;
            if (mag == 0)
                encode_ref = 8'h7f;
            else
                encode_ref = {x[7], 7'($rtoi(16.0 * $ln($itor(mag)) / $ln(2.0) + 0.5))};
        end
    endfunction

    function automatic real decode_ref(input logic [7:0] code);
        real value;
        begin
            if (code[6:0] > 7'd112)
                value = 0.0;
            else
                value = 2.0 ** ($itor({25'd0, code[6:0]}) / 16.0);
            decode_ref = code[7] ? -value : value;
        end
    endfunction

    function automatic signed [15:0] product_ref(
        input logic [7:0] x, input logic [7:0] y
    );
        real p;
        begin
            p = decode_ref(x) * decode_ref(y);
            product_ref = 16'($rtoi(p < 0.0 ? p - 0.5 : p + 0.5));
        end
    endfunction

    logic [3:0] pending;
    logic [15:0] history [0:3];
    integer raw_count, int_count;

    // Record the current pair at history[0], advance the clock and wait
    // until all nonblocking assignments have settled before checking outputs.
    task automatic tick(input logic reset_in, input logic valid_in, input logic [15:0] ab);
        logic signed [15:0] expected;
        begin
            rst = reset_in;
            in_valid = valid_in;
            {a, b} = ab;
            history[3] = history[2];
            history[2] = history[1];
            history[1] = history[0];
            history[0] = ab;
            pending = rst ? 4'b0 : {pending[2:0], in_valid};
            #5;
            clk = 1'b1;
            #1;
            if (a_encoded !== encode_ref(a))
                $fatal(1, "Encoder x=%h got=%h expected=%h", a, a_encoded, encode_ref(a));
            if (raw_valid !== pending[2] || int_valid !== pending[3])
                $fatal(1, "Valid mismatch at %0t raw/int=%b%b expected=%b%b",
                       $time, raw_valid, int_valid, pending[2], pending[3]);
            if (pending[2]) begin
                expected = product_ref(history[2][15:8], history[2][7:0]);
                if (raw_out !== expected)
                    $fatal(1, "Log input=%h got=%0d expected=%0d", history[2], raw_out, expected);
                raw_count = raw_count + 1;
            end
            if (pending[3]) begin
                expected = product_ref(encode_ref(history[3][15:8]), encode_ref(history[3][7:0]));
                if (int_out !== expected)
                    $fatal(1, "INT8 input=%h got=%0d expected=%0d", history[3], int_out, expected);
                int_count = int_count + 1;
            end
            #4;
            clk = 1'b0;
        end
    endtask

    integer i;
    initial begin
        clk = 1'b0;
        raw_count = 0;
        int_count = 0;
        // Two accepted transactions must disappear on the next reset.
        tick(1'b1, 1'b0, 16'h0000);
        tick(1'b0, 1'b1, 16'h8080);
        tick(1'b0, 1'b1, 16'hf60a);
        tick(1'b1, 1'b1, 16'hffff);
        tick(1'b1, 1'b0, 16'h2222);
        for (i = 0; i < 65536; i = i + 1) begin
            if (i % 257 == 17) tick(1'b0, 1'b0, 16'h7f80);
            tick(1'b0, 1'b1, i[15:0]);
        end
        repeat (5) tick(1'b0, 1'b0, 16'hdead);
        if (raw_count != 65536 || int_count != 65536)
            $fatal(1, "Unexpected output counts raw=%0d INT8=%0d", raw_count, int_count);
        $display("PASS: 65536 log pairs, 65536 INT8 pairs, encoder, reset flush, bubbles and latency");
        $finish;
    end
endmodule

`default_nettype wire
