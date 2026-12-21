`timescale 1ns/1ps
`default_nettype none

// Sweep all signed operand pairs through one array row, 16 B values per issue.
// Check the data, tag and valid timing across consecutive inputs, gaps and reset.
module tb_matrix_array #(
    parameter integer A_BITS = 8,
    parameter integer B_BITS = 4,
    parameter integer CORE = 0
);
    localparam integer A_LIMIT = 1 << (A_BITS - 1);
    localparam integer B_LIMIT = 1 << (B_BITS - 1);
    localparam integer A_HIGH = (CORE == 0 && A_BITS == 8) ? 1 : 0;
    localparam integer B_HIGH = (CORE == 0 && B_BITS == 8) ? 1 : 0;
    localparam integer LAST_PART = 2*B_HIGH + A_HIGH;
    localparam integer DELAY = (CORE == 0) ? 2 : (CORE == 1) ? 3 : 0;

    logic clk, rst, in_valid;
    logic [A_BITS-1:0] a_col;
    logic [16*B_BITS-1:0] b_row;
    logic [1:0] part;
    logic [5:0] tag_in;
    wire out_valid;
    wire [5:0] tag_out;
    wire [511:0] terms;

    matrix_array #(.A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE), .ROWS(1)) dut (.*);

    // Use real arithmetic to check the direct core independently of its lookup tables.
    function automatic integer log_code(input integer x);
        integer magnitude;
        begin
            magnitude = x < 0 ? -x : x;
            log_code = $rtoi(128.0 * $ln($itor(magnitude)) / $ln(2.0) + 0.5);
        end
    endfunction

    function automatic integer reference(input integer x, input integer y);
        integer q, mag;
        begin
            if (CORE == 1 && x != 0 && y != 0) begin
                q = log_code(x) + log_code(y);
                mag = $rtoi(2.0 ** ($itor(q) / 128.0) + 0.5);
                reference = (x < 0) ^ (y < 0) ? -mag : mag;
            end else begin
                reference = x * y;
            end
        end
    endfunction

    // Combine shifted digit terms before comparing with an ordinary signed product.
    integer checked;
    integer partial [0:15];
    task automatic score(input integer x, input integer base, input integer digit);
        integer lane, value, expected;
        begin
            for (lane = 0; lane < 16; lane = lane + 1) begin
                value = $signed(terms[lane*32 +: 32]);
                partial[lane] = (digit == 0) ? value : partial[lane] + value;
                if (digit == LAST_PART) begin
                    expected = reference(x, base + lane);
                    if (partial[lane] !== expected)
                        $fatal(1, "core=%0d a=%0d b=%0d got=%0d expected=%0d",
                               CORE, x, base + lane, partial[lane], expected);
                    checked = checked + 1;
                end
            end
        end
    endtask

    // Delay the inputs for the expected latency so a late result cannot pass unnoticed.
    logic [3:0] pending;
    logic [5:0] tags [0:3];
    integer xs [0:3], bases [0:3], digits [0:3];
    task automatic tick(input logic reset, input logic valid,
                        input integer x, input integer base, input integer digit);
        integer i;
        begin
            rst = reset;
            in_valid = valid;
            a_col = x[A_BITS-1:0];
            part = digit[1:0];
            tag_in = tag_in + 1'b1;
            for (i = 0; i < 16; i = i + 1)
                b_row[i*B_BITS +: B_BITS] = base + i;

            pending = reset ? 4'b0 : {pending[2:0], valid};
            for (i = 3; i > 0; i = i - 1) begin
                xs[i] = xs[i-1];
                bases[i] = bases[i-1];
                digits[i] = digits[i-1];
                tags[i] = tags[i-1];
            end
            xs[0] = x;
            bases[0] = base;
            digits[0] = digit;
            tags[0] = tag_in;

            #5 clk = 1;
            #1;
            if (out_valid !== pending[DELAY])
                $fatal(1, "Unexpected valid at %0t", $time);
            if (pending[DELAY]) begin
                if (tag_out !== tags[DELAY])
                    $fatal(1, "Tag mismatch at %0t", $time);
                score(xs[DELAY], bases[DELAY], digits[DELAY]);
            end
            #4 clk = 0;
        end
    endtask

    integer a, b, hi_a, hi_b;
    initial begin
        clk = 0;
        tag_in = 0;
        checked = 0;
        tick(1, 0, 0, 0, 0);
        tick(0, 1, -1, -B_LIMIT, 0);
        tick(1, 1, -2, -B_LIMIT, 0);
        checked = 0;

        for (a = -A_LIMIT; a < A_LIMIT; a = a + 1)
            for (b = -B_LIMIT; b < B_LIMIT; b = b + 16)
                for (hi_b = 0; hi_b <= B_HIGH; hi_b = hi_b + 1)
                    for (hi_a = 0; hi_a <= A_HIGH; hi_a = hi_a + 1) begin
                        if (tag_in[3:0] == 4'd7) tick(0, 0, 0, 0, 0);
                        tick(0, 1, a, b, 2*hi_b + hi_a);
                    end
        repeat (4) tick(0, 0, 0, 0, 0);
        if (checked != (1 << (A_BITS+B_BITS)))
            $fatal(1, "Unexpected result count %0d", checked);
        $display("PASS matrix_array core=%0d %0dx%0d pairs=%0d", CORE, A_BITS, B_BITS, checked);
        $finish;
    end
endmodule

`default_nettype wire
