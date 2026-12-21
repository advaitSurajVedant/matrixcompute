`timescale 1ns/1ps
`default_nettype none

// Split A[M,K] x B[K,N] into ceil(M/16) x ceil(N/16) output tiles.
// For C[i,j], fetch A[i,p] and B[p,j] for every K block p. Only K's
// final block can be short. Mask the final output edges at writeback.
// The last read drains posted writes before DONE becomes visible.
module matrix_scheduler #(
    parameter integer A_BITS = 8, B_BITS = 4
) (
    input  wire          clk, rst, start, wide_out,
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
    output wire [256*A_BITS-1:0] a_tile,
    output wire [256*B_BITS-1:0] b_tile,
    output wire [4:0]    valid_k,
    output wire          first_k, last_k,
    input  wire          out_valid,
    output wire          out_ready,
    input  wire [8191:0] c_tile
);
    localparam [3:0] BAD_DIMS = 2, UNALIGNED = 3, BAD_RANGE = 4,
                     READ_ERROR = 5, WRITE_ERROR = 6, K_OVERFLOW = 7;

    localparam integer A_BYTES = 32 * A_BITS;
    localparam integer B_BYTES = 32 * B_BITS;
    localparam integer A_SHIFT = $clog2(A_BYTES);
    localparam integer B_SHIFT = $clog2(B_BYTES);
    localparam [31:0] MAX_K = 32'h7fff_ffff >> (A_BITS + B_BITS - 2);

    // The CSR bank holds the descriptor stable until completion.
    // Round up without overflowing a 32-bit dimension. Use an extra
    // bit for the case ceil((2^32-1)/16) = 2^28.
    wire [28:0] rows  = {1'b0,m[31:4]} + (|m[3:0]);
    wire [28:0] cols  = {1'b0,n[31:4]} + (|n[3:0]);
    wire [28:0] depth = {1'b0,k[31:4]} + (|k[3:0]);
    wire [63:0] a_stride = {35'd0,depth} << A_SHIFT;
    wire [63:0] b_stride = {35'd0,cols} << B_SHIFT;

    // Include padding in the physical bounds. A/B can share read-only
    // storage. C must be disjoint. The largest wide tile count needs
    // 67 bits after conversion to bytes, before checking the DMA limit.
    wire [56:0] a_count = rows * depth;
    wire [56:0] b_count = depth * cols;
    wire [56:0] c_count = rows * cols;
    wire [66:0] a_end = a_addr + ({10'b0,a_count} << A_SHIFT) - 1;
    wire [66:0] b_end = b_addr + ({10'b0,b_count} << B_SHIFT) - 1;
    wire [66:0] c_end = c_addr + ({10'b0,c_count} << (wide_out ? 10 : A_SHIFT)) - 1;
    wire invalid_range = |{a_end[66:64], b_end[66:64], c_end[66:64]} ||
                         (c_addr <= a_end && a_addr <= c_end) ||
                         (c_addr <= b_end && b_addr <= c_end);

    typedef enum logic [3:0] {
        IDLE, GET_A, WAIT_A, GET_B, WAIT_B, WAIT_C,
        PUT_C, WAIT_WRITE, FENCE, WAIT_FENCE
    } state_t;
    state_t state;
    logic [28:0] i, j, p;
    logic [63:0] a_row, b_col;
    logic [63:0] a_ptr, b_ptr, c_ptr;
    logic [3:0] beat;
    wire last_a_beat = beat == A_BYTES/64 - 1;
    wire last_b_beat = beat == B_BYTES/64 - 1;
    wire last_output_beat = wide_out ? (beat == 15) : last_a_beat;
    wire space;
    wire last_p = p == depth - 1'b1;
    wire last_col = j == cols - 1'b1;
    wire last_row = i == rows - 1'b1;
    wire failed = rsp_valid && rsp_error;

    assign core_rst = rst || start || failed;
    matrix_inputs #(.A_BITS(A_BITS), .B_BITS(B_BITS)) inputs_q (
        .clk(clk), .rst(core_rst), .space(space),
        .put_a(state == WAIT_A && rsp_valid),
        .put_b(state == WAIT_B && rsp_valid),
        .data(rsp_rdata), .beat(beat[1:0]),
        .is_first(p == 0), .is_last(last_p),
        .k_count(last_p && |k[3:0] ? {1'b0,k[3:0]} : 5'd16), .valid_k(valid_k),
        .in_valid(in_valid), .in_ready(in_ready), .a_tile(a_tile),
        .b_tile(b_tile), .first_k(first_k), .last_k(last_k)
    );

    // No more input will be enqueued in WAIT_C. Wait for the core
    // to accept the last pair before taking its result.
    assign out_ready = state == WAIT_C && !in_valid;
    assign req_valid = (state == GET_A && space) || state == GET_B ||
                       state == PUT_C || state == FENCE;
    assign req_write = state == PUT_C;
    wire [63:0] read_base = state == GET_A ? a_ptr : b_ptr;
    assign req_addr = (state == GET_A || state == GET_B) ?
                      read_base + {54'd0,beat,6'd0} : c_ptr;

    wire [4:0] valid_rows = (last_row && |m[3:0]) ? {1'b0,m[3:0]} : 5'd16;
    wire [4:0] valid_cols = (last_col && |n[3:0]) ? {1'b0,n[3:0]} : 5'd16;
    matrix_output #(.ELEM_BITS(A_BITS)) output_buffer (
        .clk(clk), .capture(out_valid && out_ready), .wide_out(wide_out),
        .valid_rows(valid_rows), .valid_cols(valid_cols), .c_tile(c_tile),
        .beat(beat), .data(req_wdata)
    );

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
                    if (m == 0 || n == 0 || k == 0)
                        fault <= BAD_DIMS;
                    else if (k > MAX_K)
                        fault <= K_OVERFLOW;
                    else if (|{a_addr[5:0], b_addr[5:0], c_addr[5:0]})
                        fault <= UNALIGNED;
                    else if (invalid_range)
                        fault <= BAD_RANGE;
                    else begin
                        beat <= 0;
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
                WAIT_A: if (rsp_valid) begin
                    beat <= last_a_beat ? 0 : beat + 1'b1;
                    state <= last_a_beat ? GET_B : GET_A;
                end
                GET_B: if (req_ready) state <= WAIT_B;
                WAIT_B: if (rsp_valid) begin
                    beat <= last_b_beat ? 0 : beat + 1'b1;
                    if (!last_b_beat) state <= GET_B;
                    else if (last_p) state <= WAIT_C;
                    else begin
                        p <= p + 1'b1;
                        a_ptr <= a_ptr + A_BYTES;
                        b_ptr <= b_ptr + b_stride;
                        state <= GET_A;
                    end
                end
                WAIT_C: if (out_valid && out_ready) state <= PUT_C;
                PUT_C: if (req_ready) state <= WAIT_WRITE;
                WAIT_WRITE: if (rsp_valid) begin
                    if (!last_output_beat) begin
                        beat <= beat + 1'b1;
                        c_ptr <= c_ptr + 64;
                        state <= PUT_C;
                    end else if (last_row && last_col) begin
                        state <= FENCE;
                    end else begin
                        // Advance one C tile. Restart the reduction at p=0.
                        c_ptr <= c_ptr + 64;
                        beat <= 0;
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
                            b_col <= b_col + B_BYTES;
                            b_ptr <= b_col + B_BYTES;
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
