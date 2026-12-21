`timescale 1ns/1ps
`default_nettype none

// Decode the locked job into padded tile counts and byte strides. Validate
// every DMA range before the scheduler can issue its first memory request.
// Completion checks fault at START. The address generator uses the strides.
module matrix_descriptor #(
    parameter integer A_BITS = 8, B_BITS = 4
) (
    input  wire [31:0] m, n, k,
    input  wire [63:0] a_addr, b_addr, c_addr,
    input  wire        wide_out,
    output wire [28:0] rows, cols, depth,
    output wire [63:0] a_stride, b_stride,
    output logic [3:0] fault
);
    localparam [3:0] BAD_DIMS = 2, UNALIGNED = 3, BAD_RANGE = 4, K_OVERFLOW = 7;

    localparam integer A_BYTES = 32 * A_BITS;
    localparam integer B_BYTES = 32 * B_BITS;
    localparam integer A_SHIFT = $clog2(A_BYTES);
    localparam integer B_SHIFT = $clog2(B_BYTES);
    localparam [31:0] MAX_K = 32'h7fff_ffff >> (A_BITS + B_BITS - 2);

    // The CSR bank holds the descriptor stable until completion.
    // Round up without overflowing a 32-bit dimension. Use an extra
    // bit for the case ceil((2^32-1)/16) = 2^28.
    assign rows  = {1'b0,m[31:4]} + (|m[3:0]);
    assign cols  = {1'b0,n[31:4]} + (|n[3:0]);
    assign depth = {1'b0,k[31:4]} + (|k[3:0]);
    assign a_stride = {35'd0,depth} << A_SHIFT;
    assign b_stride = {35'd0,cols} << B_SHIFT;

    // Include padding in the physical bounds. A/B can share read-only
    // storage. C must be disjoint. The largest wide tile count needs
    // 67 bits after conversion to bytes, before checking the DMA limit.
    // K_OVERFLOW takes priority over range faults. Only the two range
    // multipliers can use this bound. Keep the externally visible depth
    // and strides full width even for rejected jobs.
    localparam integer DEPTH_BITS = $clog2(((MAX_K + 15) >> 4) + 1);
    wire [DEPTH_BITS-1:0] range_depth = depth[DEPTH_BITS-1:0];
    wire [56:0] a_count = rows * range_depth;
    wire [56:0] b_count = range_depth * cols;
    wire [56:0] c_count = rows * cols;
    wire [66:0] a_end = a_addr + ({10'b0,a_count} << A_SHIFT) - 1;
    wire [66:0] b_end = b_addr + ({10'b0,b_count} << B_SHIFT) - 1;
    wire [66:0] c_end = c_addr + ({10'b0,c_count} << (wide_out ? 10 : A_SHIFT)) - 1;
    wire invalid_range = |{a_end[66:64], b_end[66:64], c_end[66:64]} ||
                         (c_addr <= a_end && a_addr <= c_end) ||
                         (c_addr <= b_end && b_addr <= c_end);

    always_comb begin
        if (m == 0 || n == 0 || k == 0)
            fault = BAD_DIMS;
        else if (k > MAX_K)
            fault = K_OVERFLOW;
        else if (|{a_addr[5:0], b_addr[5:0], c_addr[5:0]})
            fault = UNALIGNED;
        else if (invalid_range)
            fault = BAD_RANGE;
        else
            fault = 0;
    end
endmodule

`default_nettype wire
