`timescale 1ns/1ps
`default_nettype none

// One CPU command computes A[M,K] x B[K,N]. The register bank holds
// the descriptor. The scheduler supplies addresses and handshakes while
// the payload flows directly between DMA, the input FIFO and writeback.
// CORE, operand widths and physical rows are fixed when the design is built.
module matrix_processor #(
    parameter integer A_BITS = 8, B_BITS = 4, CORE = 0, ROWS = 16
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
    // Command and status. The processor accepts one job at a time.
    wire start, busy, done, core_present, wide_out;
    wire [3:0] fault;
    wire [63:0] a_addr, b_addr, c_addr;
    wire [31:0] m, n, k;
    wire [4:0] shift;

    // One 64-byte request and its response. Only the DMA adapter drives AXI.
    wire req_valid, req_ready, req_write, rsp_valid, rsp_error;
    wire [63:0] req_addr;
    wire [511:0] req_wdata, rsp_rdata;

    // Scheduler metadata accompanies each input pair through the FIFO.
    wire core_rst, space, put_a, put_b, is_first, is_last;
    wire [3:0] beat;
    wire [4:0] k_count, valid_rows, valid_cols;

    // Compute handshakes operate on complete tiles, independently of AXI timing.
    wire in_valid, in_ready, first_k, last_k, out_valid, out_ready;
    wire [4:0] valid_k;
    wire [256*A_BITS-1:0] a_tile;
    wire [256*B_BITS-1:0] b_tile;
    wire [8191:0] c_tile;

    matrix_regs #(.A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE)) registers (
        .start(start), .busy(busy), .done(done), .fault(fault), .core_present(core_present),
        .a_addr(a_addr), .b_addr(b_addr), .c_addr(c_addr),
        .m(m), .n(n), .k(k), .wide_out(wide_out), .shift(shift),
        .*  // clk, rst and the external s_axil_* bus
    );

    matrix_scheduler #(.A_BITS(A_BITS), .B_BITS(B_BITS)) scheduler (
        .clk(clk), .rst(rst), .start(start), .done(done), .fault(fault),
        .a_addr(a_addr), .b_addr(b_addr), .c_addr(c_addr),
        .m(m), .n(n), .k(k), .wide_out(wide_out), .core_rst(core_rst),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write),
        .req_addr(req_addr), .rsp_valid(rsp_valid), .rsp_error(rsp_error),
        .beat(beat), .space(space), .put_a(put_a), .put_b(put_b),
        .is_first(is_first), .is_last(is_last), .k_count(k_count),
        .in_valid(in_valid), .out_valid(out_valid), .out_ready(out_ready),
        .valid_rows(valid_rows), .valid_cols(valid_cols)
    );

    matrix_axi dma (
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write),
        .req_addr(req_addr), .req_wdata(req_wdata), .rsp_valid(rsp_valid),
        .rsp_error(rsp_error), .rsp_rdata(rsp_rdata),
        .*  // clk, rst and the external m_axi_* bus
    );

    matrix_inputs #(.A_BITS(A_BITS), .B_BITS(B_BITS)) inputs_q (
        .clk(clk), .rst(core_rst), .space(space), .put_a(put_a), .put_b(put_b),
        .data(rsp_rdata), .beat(beat[1:0]),
        .is_first(is_first), .is_last(is_last), .k_count(k_count),
        .in_valid(in_valid), .in_ready(in_ready), .a_tile(a_tile), .b_tile(b_tile),
        .first_k(first_k), .last_k(last_k), .valid_k(valid_k)
    );

    matrix_multiply #(.A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE), .ROWS(ROWS)) multiply (
        .clk(clk), .rst(core_rst), .present(core_present),
        .in_valid(in_valid), .in_ready(in_ready), .a_tile(a_tile), .b_tile(b_tile),
        .first_k(first_k), .last_k(last_k), .valid_k(valid_k),
        .wide_out(wide_out), .shift(shift),
        .out_valid(out_valid), .out_ready(out_ready), .c_tile(c_tile)
    );

    matrix_output #(.ELEM_BITS(A_BITS)) output_buffer (
        .clk(clk), .capture(out_valid && out_ready), .wide_out(wide_out),
        .valid_rows(valid_rows), .valid_cols(valid_cols), .c_tile(c_tile),
        .beat(beat), .data(req_wdata)
    );
endmodule

`default_nettype wire
