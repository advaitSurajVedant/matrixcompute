`timescale 1ns/1ps
`default_nettype none

// One CPU command computes A[M,K] x B[K,N]. Fetch, computation and
// writeback run independently. The core can hold one completed tile if
// writeback stalls, so a single output snapshot is enough for overlap.
module matrix_processor #(
    parameter integer A_BITS = 8, B_BITS = 4, CORE = 0, ROWS = 16,
    parameter integer INPUT_DEPTH = 8, OUTPUT_DEPTH = 1,
    parameter integer MAX_READ_OUTSTANDING = 16, MAX_WRITE_OUTSTANDING = 24,
    parameter integer CONVERTERS = 16, A_PANEL = 0
) (
    input  wire clk,
    input  wire rst,

    input  wire [31:0] s_axil_awaddr,
    input  wire        s_axil_awvalid,
    output wire        s_axil_awready,
    input  wire [31:0] s_axil_wdata,
    input  wire [3:0]  s_axil_wstrb,
    input  wire        s_axil_wvalid,
    output wire        s_axil_wready,
    output wire  [1:0] s_axil_bresp,
    output wire        s_axil_bvalid,
    input  wire        s_axil_bready,

    input  wire [31:0] s_axil_araddr,
    input  wire        s_axil_arvalid,
    output wire        s_axil_arready,
    output wire  [31:0] s_axil_rdata,
    output wire  [1:0]  s_axil_rresp,
    output wire         s_axil_rvalid,
    input  wire         s_axil_rready,

    output wire [63:0]  m_axi_awaddr,
    output wire [15:0]  m_axi_awid,
    output wire [7:0]   m_axi_awlen,
    output wire [2:0]   m_axi_awsize,
    output wire [1:0]   m_axi_awburst,
    output wire         m_axi_awvalid,
    input  wire         m_axi_awready,
    output wire  [511:0] m_axi_wdata,
    output wire [63:0]  m_axi_wstrb,
    output wire         m_axi_wlast,
    output wire         m_axi_wvalid,
    input  wire         m_axi_wready,
    input  wire [15:0]  m_axi_bid,
    input  wire [1:0]   m_axi_bresp,
    input  wire         m_axi_bvalid,
    output wire         m_axi_bready,

    output wire [63:0]  m_axi_araddr,
    output wire [15:0]  m_axi_arid,
    output wire [7:0]   m_axi_arlen,
    output wire [2:0]   m_axi_arsize,
    output wire [1:0]   m_axi_arburst,
    output wire         m_axi_arvalid,
    input  wire         m_axi_arready,
    input  wire [15:0]  m_axi_rid,
    input  wire [511:0] m_axi_rdata,
    input  wire [1:0]   m_axi_rresp,
    input  wire         m_axi_rlast,
    input  wire         m_axi_rvalid,
    output wire         m_axi_rready
);
    if (INPUT_DEPTH < 1 || OUTPUT_DEPTH < 1 ||
        MAX_READ_OUTSTANDING < 1 || MAX_READ_OUTSTANDING > 65536 || MAX_WRITE_OUTSTANDING < 1) begin : invalid_buffers
        initial $fatal(1, "Positive FIFO depths and DMA limits required, with at most 65536 read IDs");
    end

    // Command and descriptor validation
    wire start, busy, done, core_present, wide_out;
    wire [3:0] fault, descriptor_fault;
    wire [63:0] a_addr, b_addr, c_addr, a_stride, b_stride;
    wire [31:0] m, n, k;
    wire [28:0] rows, cols, depth;
    wire [4:0] shift;
    wire launch, running, read_enable, fence_valid;
    wire [63:0] fence_addr;
    wire job_reset = rst || start;

    matrix_regs #(.A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE)) registers (
        .start(start), .busy(busy), .done(done), .fault(fault), .core_present(core_present),
        .a_addr(a_addr), .b_addr(b_addr), .c_addr(c_addr),
        .m(m), .n(n), .k(k), .wide_out(wide_out), .shift(shift),
        .*  // clk, rst and the external s_axil_* bus
    );

    matrix_descriptor #(.A_BITS(A_BITS), .B_BITS(B_BITS)) descriptor (
        .m(m), .n(n), .k(k), .wide_out(wide_out),
        .a_addr(a_addr), .b_addr(b_addr), .c_addr(c_addr),
        .rows(rows), .cols(cols), .depth(depth),
        .a_stride(a_stride), .b_stride(b_stride), .fault(descriptor_fault)
    );

    // Reserve on the first request (A or a B-only hit), advance on B.
    localparam integer SLOT_BITS = INPUT_DEPTH > 1 ? $clog2(INPUT_DEPTH) : 1;
    wire [SLOT_BITS-1:0] reserve_ptr, fetch_slot, data_slot;
    wire [2:0] fetch_bank, data_bank;
    wire address_valid, space, is_first, is_last, final_tile;
    wire [4:0] k_count, row_count, col_count;
    wire [63:0] src_a, src_b, dest;
    wire push, advance, later_column;
    // One panel holds four K blocks. Longer reductions use ordinary reads.
    wire reuse_a = A_PANEL && depth <= 4 && later_column;

    matrix_address #(.A_BITS(A_BITS), .B_BITS(B_BITS)) addresses (
        .clk(clk), .rst(rst), .launch(launch), .advance(advance), .wide_out(wide_out),
        .a_addr(a_addr), .b_addr(b_addr), .c_addr(c_addr), .a_stride(a_stride), .b_stride(b_stride),
        .rows(rows), .cols(cols), .depth(depth), .m_tail(m[3:0]), .n_tail(n[3:0]), .k_tail(k[3:0]),
        .later_column(later_column), .valid(address_valid), .src_a(src_a), .src_b(src_b), .dest(dest),
        .first_k(is_first), .last_k(is_last), .final_tile(final_tile),
        .valid_k(k_count), .valid_rows(row_count), .valid_cols(col_count)
    );

    wire fetch_valid, req_ready, data_valid, read_idle, read_error;
    wire [63:0] fetch_addr;
    wire [2:0] fetch_beats;
    wire [511:0] data;

    matrix_scheduler #(.A_BITS(A_BITS), .B_BITS(B_BITS), .SLOT_BITS(SLOT_BITS)) scheduler (
        .clk(clk), .rst(job_reset), .running(running), .space(space), .reserve_ptr(reserve_ptr),
        .reuse_a(reuse_a), .address_valid(address_valid), .push(push), .advance(advance), .src_a(src_a), .src_b(src_b),
        .valid(fetch_valid), .ready(req_ready), .addr(fetch_addr), .beats(fetch_beats),
        .slot(fetch_slot), .bank(fetch_bank)
    );

    // The fence uses the read port only after all output tiles are acknowledged.
    matrix_read_dma #(.MAX_READ_OUTSTANDING(MAX_READ_OUTSTANDING), .SLOT_BITS(SLOT_BITS)) read_dma (
        .clk(clk), .rst(job_reset), .enable(read_enable),
        .req_valid(fetch_valid || fence_valid), .req_ready(req_ready),
        .req_addr(fence_valid ? fence_addr : fetch_addr), .req_beats(fence_valid ? 3'd1 : fetch_beats),
        .req_slot(fetch_slot), .req_bank(fetch_bank), .data_slot(data_slot), .data_bank(data_bank),
        .data_valid(data_valid), .data(data), .idle(read_idle), .error(read_error),
        .*  // AXI AR and R
    );

    // Filled pairs leave in order. Tags carry edge dimensions even when
    // the address generator has already moved on to a different output tile.
    wire pair_valid, pop, first_k, last_k, pair_final;
    wire [4:0] valid_k, pair_rows, pair_cols;
    wire [63:0] pair_dest;
    wire [256*A_BITS-1:0] a_tile;
    wire [256*B_BITS-1:0] b_tile;

    matrix_input_fifo #(.A_BITS(A_BITS), .B_BITS(B_BITS), .INPUT_DEPTH(INPUT_DEPTH), .A_PANEL(A_PANEL)) inputs_q (
        .clk(clk), .rst(job_reset), .reuse_a(reuse_a), .space(space), .push(push), .dest(dest),
        .is_first(is_first), .is_last(is_last), .final_tile(final_tile),
        .k_count(k_count), .row_count(row_count), .col_count(col_count),
        .reserve_ptr(reserve_ptr), .data_slot(data_slot), .data_bank(data_bank),
        .data_valid(data_valid && running), .data(data),
        .pair_valid(pair_valid), .pop(pop), .a_tile(a_tile), .b_tile(b_tile),
        .first_k(first_k), .last_k(last_k), .valid_k(valid_k), .pair_final(pair_final),
        .pair_rows(pair_rows), .pair_cols(pair_cols), .pair_dest(pair_dest)
    );

    wire in_valid, in_ready, out_valid, out_ready;
    wire output_space, capture, result_final;
    wire [63:0] result_addr;
    wire [4:0] result_rows, result_cols;
    wire [8191:0] c_tile;
    wire core_rst = rst || !running;

    matrix_dispatch dispatch (
        .clk(clk), .running(running),
        .pair_valid(pair_valid), .first_k(first_k), .pair_final(pair_final),
        .pair_dest(pair_dest), .pair_rows(pair_rows), .pair_cols(pair_cols),
        .pop(pop), .in_valid(in_valid), .in_ready(in_ready),
        .out_valid(out_valid), .out_ready(out_ready),
        .output_space(output_space), .capture(capture), .result_final(result_final),
        .result_addr(result_addr), .result_rows(result_rows), .result_cols(result_cols)
    );

    matrix_multiply #(.A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE), .ROWS(ROWS),
                      .CONVERTERS(CONVERTERS)) multiply (
        .clk(clk), .rst(core_rst), .present(core_present),
        .in_valid(in_valid), .in_ready(in_ready), .a_tile(a_tile), .b_tile(b_tile),
        .first_k(first_k), .last_k(last_k), .valid_k(valid_k), .valid_rows(pair_rows),
        .wide_out(wide_out), .shift(shift),
        .out_valid(out_valid), .out_ready(out_ready), .c_tile(c_tile)
    );

    // A fault stops issue but never resets a live AXI transfer. The head
    // snapshot stays available until the write engine has drained.
    wire tile_valid, tile_final, tile_done, write_idle, write_error;
    wire [63:0] tile_addr;
    wire [4:0] tile_beats;
    wire [3:0] beat;
    wire [511:0] tile_data;

    matrix_output_fifo #(.A_BITS(A_BITS), .OUTPUT_DEPTH(OUTPUT_DEPTH)) outputs_q (
        .clk(clk), .rst(job_reset), .wide_out(wide_out), .space(output_space),
        .capture(capture), .result_addr(result_addr), .result_rows(result_rows),
        .result_cols(result_cols), .result_final(result_final), .c_tile(c_tile),
        .tile_valid(tile_valid), .tile_final(tile_final), .tile_addr(tile_addr),
        .tile_beats(tile_beats), .beat(beat), .tile_data(tile_data), .tile_done(tile_done)
    );

    matrix_write_dma #(.MAX_WRITE_OUTSTANDING(MAX_WRITE_OUTSTANDING)) write_dma (
        .clk(clk), .rst(job_reset), .enable(running),
        .tile_valid(tile_valid), .tile_final(tile_final), .tile_addr(tile_addr), .tile_beats(tile_beats),
        .tile_data(tile_data), .beat(beat), .tile_done(tile_done),
        .idle(write_idle), .error(write_error),
        .*  // AXI AW, W and B
    );

    matrix_completion completion (
        .clk(clk), .rst(rst), .start(start), .descriptor_fault(descriptor_fault),
        .read_idle(read_idle), .write_idle(write_idle),
        .read_error(read_error), .write_error(write_error),
        .tile_done(tile_done), .tile_final(tile_final), .tile_addr(tile_addr), .tile_beats(tile_beats),
        .req_ready(req_ready), .data_valid(data_valid), .launch(launch), .running(running),
        .fence_valid(fence_valid), .fence_addr(fence_addr), .read_enable(read_enable),
        .done(done), .fault(fault)
    );
endmodule

`default_nettype wire
