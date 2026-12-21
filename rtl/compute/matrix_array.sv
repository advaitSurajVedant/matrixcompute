`timescale 1ns/1ps
`default_nettype none

// Broadcast one A column and one B row to a ROWS-by-16 grid each valid cycle.
// Each lane returns a signed 32-bit term for its output accumulator. The exact
// log core emits one shifted digit product per issue, the other cores a full product.
module matrix_array #(
    parameter integer A_BITS = 8,
    parameter integer B_BITS = 4,
    parameter integer CORE = 0,  // 0 exact log, 1 direct log, 2 integer
    parameter integer ROWS = 16
) (
    input  wire clk, rst, in_valid,
    input  wire [ROWS*A_BITS-1:0] a_col,
    input  wire [16*B_BITS-1:0] b_row,
    input  wire [1:0] part,
    input  wire [5:0] tag_in,
    output wire out_valid,
    output wire [5:0] tag_out,
    output wire [ROWS*16*32-1:0] terms
);
    localparam integer WIDTH = A_BITS + B_BITS;
    localparam integer STAGES = (CORE == 0) ? 3 : (CORE == 1) ? 4 : 1;

    if (CORE < 0 || CORE > 2 || ROWS < 1 ||
        (A_BITS != 4 && A_BITS != 8) || (B_BITS != 4 && B_BITS != 8)) begin : invalid
        initial $fatal(1, "Invalid matrix_array configuration");
    end

    // Tags follow the selected datapath. Only valid bits need clearing on reset.
    logic [STAGES-1:0] valid;
    logic [6*STAGES-1:0] tag;
    integer stage;
    always_ff @(posedge clk) begin
        valid[0] <= !rst && in_valid;
        tag[0 +: 6]   <= tag_in;
        for (stage = 1; stage < STAGES; stage = stage + 1) begin
            valid[stage] <= !rst && valid[stage-1];
            tag[6*stage +: 6]   <= tag[6*(stage-1) +: 6];
        end
    end
    assign out_valid = valid[STAGES-1];
    assign tag_out = tag[6*(STAGES-1) +: 6];

    // Assemble each row locally before joining the array-wide result.
    wire [511:0] row_terms [0:ROWS-1];
    for (genvar r = 0; r < ROWS; r = r+1) begin : combine
        assign terms[r*512 +: 512] = row_terms[r];
    end

    if (CORE == 2) begin : integer_array
        // Register a row at a time so all 16 products reach the bus together.
        function automatic [511:0] multiply_row(
            input signed [A_BITS-1:0] a, input [16*B_BITS-1:0] b
        );
            logic signed [WIDTH-1:0] product;
            for (integer j = 0; j < 16; j = j+1) begin
                product = a * $signed(b[j*B_BITS +: B_BITS]);
                multiply_row[j*32 +: 32] = {{(32-WIDTH){product[WIDTH-1]}}, product};
            end
        endfunction

        for (genvar i = 0; i < ROWS; i = i + 1) begin : rows
            logic [511:0] products;
            always_ff @(posedge clk)
                products <= multiply_row(a_col[i*A_BITS +: A_BITS], b_row);
            assign row_terms[i] = products;
        end
    end else begin : log_array
        wire [9:0] a_q [0:ROWS-1], b_q [0:15];
        wire [ROWS-1:0] a_negative, a_zero;
        wire [15:0] b_negative, b_zero;
        // Bit 0 selects A's high digit, bit 1 selects B's. Delay both with the encoders.
        // Tie off absent high digits so the lane shift mux loses impossible cases.
        logic [1:0] encoded_part;
        always_ff @(posedge clk)
            encoded_part <= part & {B_BITS == 8, A_BITS == 8};

        for (genvar i = 0; i < ROWS; i = i + 1) begin : encode_a
            log_encode #(.BITS(A_BITS), .DIRECT(CORE == 1)) enc (
                .clk(clk), .value(a_col[i*A_BITS +: A_BITS]), .high(part[0]),
                .q(a_q[i]), .negative(a_negative[i]), .zero(a_zero[i])
            );
        end
        for (genvar j = 0; j < 16; j = j + 1) begin : encode_b
            log_encode #(.BITS(B_BITS), .DIRECT(CORE == 1)) enc (
                .clk(clk), .value(b_row[j*B_BITS +: B_BITS]), .high(part[1]),
                .q(b_q[j]), .negative(b_negative[j]), .zero(b_zero[j])
            );
        end

        for (genvar i = 0; i < ROWS; i = i + 1) begin : rows
            for (genvar j = 0; j < 16; j = j + 1) begin : cols
                wire negative = a_negative[i] ^ b_negative[j];
                wire zero = a_zero[i] | b_zero[j];
                wire signed [31:0] term;
                if (CORE == 0) begin : exact
                    log_exact lane (
                        .clk(clk), .a_log(a_q[i][5:0]), .b_log(b_q[j][5:0]),
                        .negative(negative), .zero(zero), .part(encoded_part), .term(term)
                    );
                end else begin : direct
                    log_direct #(.WIDTH(WIDTH)) lane (
                        .clk(clk), .a_log(a_q[i]), .b_log(b_q[j]),
                        .negative(negative), .zero(zero), .term(term)
                    );
                end
                assign row_terms[i][j*32 +: 32] = term;
            end
        end
    end
endmodule

`default_nettype wire
