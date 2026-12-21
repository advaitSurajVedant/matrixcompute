`timescale 1ns/1ps
`default_nettype none

// Single-clock accelerator. AXI4-Lite carries commands. The 512-bit
// AXI4 requester moves tiles in a flat DMA-visible address space.
module matrix_processor #(
    parameter integer ELEM_BITS = 4   // signed 4 or 8 bits per input element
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
    if (ELEM_BITS != 4 && ELEM_BITS != 8) begin : invalid_format
        initial $fatal(1, "ELEM_BITS must be 4 or 8");
    end
    wire start, busy, done, core_present;
    wire [3:0] fault;
    wire [63:0] a_addr, b_addr, c_addr;
    wire [31:0] m, n, k;

    wire req_valid, req_ready, req_write, rsp_valid, rsp_error;
    wire [63:0] req_addr;
    wire [511:0] req_wdata, rsp_rdata;

    wire core_rst, in_valid, in_ready, first_k, last_k;
    wire [256*ELEM_BITS-1:0] a_tile, b_tile;
    wire wide_out;
    wire out_valid, out_ready;
    wire [8191:0] c_tile;

    // All identically named bus and handshake signals connect directly.
    matrix_regs      #(.ELEM_BITS(ELEM_BITS)) registers (.*);
    matrix_axi                                dma       (.*);
    matrix_scheduler #(.ELEM_BITS(ELEM_BITS)) scheduler (.*);
    matrix_multiply  #(.ELEM_BITS(ELEM_BITS)) multiply (
        .rst(core_rst), .present(core_present), .*
    );
endmodule

`default_nettype wire
