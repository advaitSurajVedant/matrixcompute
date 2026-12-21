`timescale 1ns/1ps
`default_nettype none

// Loop order: output row i, output column j, reduction index p.
// For each C[i,j] enqueue A[i,p] and B[p,j] in order. The multiply
// pipeline owns the reduction and returns one complete output tile.
module matrix_scheduler (
    input  wire          clk, rst, start,
    input  wire [63:0]   a_addr, b_addr, c_addr,
    input  wire [31:0]   m, n, k,
    output logic         done,
    output logic [3:0]   fault,

    output wire          req_valid, req_write,
    input  wire          req_ready,
    output wire [63:0]   req_addr,
    output wire [511:0]  req_wdata,
    input  wire          rsp_valid, rsp_error,
    input  wire [511:0]  rsp_rdata,

    output wire          core_rst,
    output wire          in_valid,
    input  wire          in_ready,
    output wire [511:0]  a_tile, b_tile,
    output wire          first_k, last_k,
    input  wire          out_valid,
    output wire          out_ready,
    input  wire [2047:0] c_tile
);
    localparam [3:0] BAD_DIMS = 2, UNALIGNED = 3, BAD_RANGE = 4,
                     READ_ERROR = 5, WRITE_ERROR = 6;

    // The CSR bank holds the descriptor stable until completion. Round
    // each dimension up to 8 and include all padding in range checks.
    wire [9:0] rows  = m[12:3] + (|m[2:0]);
    wire [9:0] cols  = n[12:3] + (|n[2:0]);
    wire [9:0] depth = k[12:3] + (|k[2:0]);
    wire [18:0] a_tiles = rows * depth;
    wire [18:0] b_tiles = depth * cols;
    wire [18:0] c_tiles = rows * cols;
    wire [63:0] a_end = a_addr + {39'd0, a_tiles, 6'd0} - 1;
    wire [63:0] b_end = b_addr + {39'd0, b_tiles, 6'd0} - 1;
    wire [63:0] c_end = c_addr + {37'd0, c_tiles, 8'd0} - 1;
    wire invalid_range = a_end < a_addr || b_end < b_addr || c_end < c_addr ||
                         (c_addr <= a_end && a_addr <= c_end) ||
                         (c_addr <= b_end && b_addr <= c_end);
    wire [63:0] a_stride = {48'd0, depth, 6'd0};
    wire [63:0] b_stride = {48'd0, cols, 6'd0};

    typedef enum logic [3:0] {
        IDLE, GET_A, WAIT_A, GET_B, WAIT_B, WAIT_C,
        PUT_C, WAIT_WRITE, FENCE, WAIT_FENCE
    } state_t;
    state_t state;
    logic [9:0] i, j, p;
    logic [63:0] a_row, b_col;
    logic [63:0] a_ptr, b_ptr, c_ptr;
    logic [2047:0] result;
    logic [1:0] beat;
    wire space;
    wire last_p = p == depth - 1'b1;
    wire last_col = j == cols - 1'b1;
    wire last_row = i == rows - 1'b1;
    wire failed = rsp_valid && rsp_error;

    assign core_rst = rst || start || failed;
    matrix_inputs inputs_q (
        .clk(clk), .rst(core_rst), .space(space),
        .put_a(state == WAIT_A && rsp_valid),
        .put_b(state == WAIT_B && rsp_valid),
        .data(rsp_rdata), .is_first(p == 0), .is_last(last_p),
        .in_valid(in_valid), .in_ready(in_ready), .a_tile(a_tile),
        .b_tile(b_tile), .first_k(first_k), .last_k(last_k)
    );

    // No more input will be enqueued in WAIT_C. Wait for the core
    // to accept the last pair before taking its result.
    assign out_ready = state == WAIT_C && !in_valid;
    assign req_valid = (state == GET_A && space) || state == GET_B ||
                       state == PUT_C || state == FENCE;
    assign req_write = state == PUT_C;
    assign req_addr = state == GET_A ? a_ptr : state == GET_B ? b_ptr : c_ptr;
    assign req_wdata = result[beat*512 +: 512];

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            done <= 0;
            fault <= 0;
        end else begin
            done <= 0;
            fault <= 0;
            if (failed) begin
                fault <= state == WAIT_WRITE ? WRITE_ERROR : READ_ERROR;
                state <= IDLE;
            end else case (state)
                IDLE: if (start) begin
                    if (m == 0 || n == 0 || k == 0 ||
                        m > 4096 || n > 4096 || k > 4096)
                        fault <= BAD_DIMS;
                    else if (|{a_addr[5:0], b_addr[5:0], c_addr[5:0]})
                        fault <= UNALIGNED;
                    else if (invalid_range)
                        fault <= BAD_RANGE;
                    else begin
                        i <= 0;
                        j <= 0;
                        p <= 0;
                        a_row <= a_addr;
                        b_col <= b_addr;
                        a_ptr <= a_addr;
                        b_ptr <= b_addr;
                        c_ptr <= c_addr;
                        state <= GET_A;
                    end
                end
                GET_A: if (req_valid && req_ready) state <= WAIT_A;
                WAIT_A: if (rsp_valid) state <= GET_B;
                GET_B: if (req_ready) state <= WAIT_B;
                WAIT_B: if (rsp_valid) begin
                    if (last_p) state <= WAIT_C;
                    else begin
                        p <= p + 1'b1;
                        a_ptr <= a_ptr + 64;
                        b_ptr <= b_ptr + b_stride;
                        state <= GET_A;
                    end
                end
                WAIT_C: if (out_valid && out_ready) begin
                    result <= c_tile;
                    beat <= 0;
                    state <= PUT_C;
                end
                PUT_C: if (req_ready) state <= WAIT_WRITE;
                WAIT_WRITE: if (rsp_valid) begin
                    if (beat != 3) begin
                        beat <= beat + 1'b1;
                        c_ptr <= c_ptr + 64;
                        state <= PUT_C;
                    end else if (last_row && last_col) begin
                        state <= FENCE;
                    end else begin
                        // Advance one C tile. Restart the reduction at p=0.
                        c_ptr <= c_ptr + 64;
                        p <= 0;
                        if (last_col) begin
                            i <= i + 1'b1;
                            j <= 0;
                            a_row <= a_row + a_stride;
                            a_ptr <= a_row + a_stride;
                            b_col <= b_addr;
                            b_ptr <= b_addr;
                        end else begin
                            j <= j + 1'b1;
                            a_ptr <= a_row;
                            b_col <= b_col + 64;
                            b_ptr <= b_col + 64;
                        end
                        state <= GET_A;
                    end
                end
                // Request an ordered read of the final output beat after
                // all write responses. C must be readable as well as writable.
                FENCE: if (req_ready) state <= WAIT_FENCE;
                WAIT_FENCE: if (rsp_valid) begin
                    done <= 1;
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
