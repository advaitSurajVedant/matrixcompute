logic flr_pending;
always_ff @(posedge clk_main_a0) begin
    if (!rst_main_n) begin
        flr_pending    <= 1'b0;
        cl_sh_flr_done <= 1'b0;
    end else begin
        flr_pending    <= sh_cl_flr_assert;
        cl_sh_flr_done <= flr_pending && !cl_sh_flr_done;
    end
end

assign cl_sh_pcim_awcache = 0;
assign cl_sh_pcim_awlock  = 0;
assign cl_sh_pcim_awprot  = 0;
assign cl_sh_pcim_awqos   = 0;
assign cl_sh_pcim_awuser  = 0;
assign cl_sh_pcim_wid     = 0;
assign cl_sh_pcim_wuser   = 0;
assign cl_sh_pcim_arcache = 0;
assign cl_sh_pcim_arlock  = 0;
assign cl_sh_pcim_arprot  = 0;
assign cl_sh_pcim_arqos   = 0;
assign cl_sh_pcim_aruser  = 0;

matrix_processor #(
    .A_BITS(8), .B_BITS(4), .CORE(MATRIX_CORE), .ROWS(MATRIX_ROWS)
) processor (
    .clk(clk_main_a0),
    .rst(!rst_main_n || flr_pending),

    .s_axil_awaddr (ocl_cl_awaddr),
    .s_axil_awvalid(ocl_cl_awvalid),
    .s_axil_awready(cl_ocl_awready),
    .s_axil_wdata  (ocl_cl_wdata),
    .s_axil_wstrb  (ocl_cl_wstrb),
    .s_axil_wvalid (ocl_cl_wvalid),
    .s_axil_wready (cl_ocl_wready),
    .s_axil_bresp  (cl_ocl_bresp),
    .s_axil_bvalid (cl_ocl_bvalid),
    .s_axil_bready (ocl_cl_bready),
    .s_axil_araddr (ocl_cl_araddr),
    .s_axil_arvalid(ocl_cl_arvalid),
    .s_axil_arready(cl_ocl_arready),
    .s_axil_rdata  (cl_ocl_rdata),
    .s_axil_rresp  (cl_ocl_rresp),
    .s_axil_rvalid (cl_ocl_rvalid),
    .s_axil_rready (ocl_cl_rready),

    .m_axi_awaddr (cl_sh_pcim_awaddr),
    .m_axi_awid   (cl_sh_pcim_awid),
    .m_axi_awlen  (cl_sh_pcim_awlen),
    .m_axi_awsize (cl_sh_pcim_awsize),
    .m_axi_awburst(cl_sh_pcim_awburst),
    .m_axi_awvalid(cl_sh_pcim_awvalid),
    .m_axi_awready(sh_cl_pcim_awready),
    .m_axi_wdata  (cl_sh_pcim_wdata),
    .m_axi_wstrb  (cl_sh_pcim_wstrb),
    .m_axi_wlast  (cl_sh_pcim_wlast),
    .m_axi_wvalid (cl_sh_pcim_wvalid),
    .m_axi_wready (sh_cl_pcim_wready),
    .m_axi_bid    (sh_cl_pcim_bid),
    .m_axi_bresp  (sh_cl_pcim_bresp),
    .m_axi_bvalid (sh_cl_pcim_bvalid),
    .m_axi_bready (cl_sh_pcim_bready),
    .m_axi_araddr (cl_sh_pcim_araddr),
    .m_axi_arid   (cl_sh_pcim_arid),
    .m_axi_arlen  (cl_sh_pcim_arlen),
    .m_axi_arsize (cl_sh_pcim_arsize),
    .m_axi_arburst(cl_sh_pcim_arburst),
    .m_axi_arvalid(cl_sh_pcim_arvalid),
    .m_axi_arready(sh_cl_pcim_arready),
    .m_axi_rid    (sh_cl_pcim_rid),
    .m_axi_rdata  (sh_cl_pcim_rdata),
    .m_axi_rresp  (sh_cl_pcim_rresp),
    .m_axi_rlast  (sh_cl_pcim_rlast),
    .m_axi_rvalid (sh_cl_pcim_rvalid),
    .m_axi_rready (cl_sh_pcim_rready)
);
