`timescale 1ns/1ps
`default_nettype none

// Verify the CPU command registers in isolation. Exercise split AXI-Lite
// writes, sticky completion, locked arguments and reset during a transfer.
module tb_matrix_regs #(
    parameter integer A_BITS = 8, B_BITS = 4, CORE = 0
);
    localparam [1:0] OKAY = 0, SLVERR = 2;
    logic clk, rst, core_present, done;
    logic [3:0] fault;
    wire start, busy, wide_out;
    wire [4:0] shift;
    wire [63:0] a_addr, b_addr, c_addr;
    wire [31:0] m, n, k;
    logic [31:0] s_axil_awaddr, s_axil_wdata, s_axil_araddr;
    logic [3:0] s_axil_wstrb;
    logic s_axil_awvalid, s_axil_wvalid, s_axil_bready;
    logic s_axil_arvalid, s_axil_rready;
    wire s_axil_awready, s_axil_wready, s_axil_bvalid;
    wire s_axil_arready, s_axil_rvalid;
    wire [1:0] s_axil_bresp, s_axil_rresp;
    wire [31:0] s_axil_rdata;
    matrix_regs #(.A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE)) dut (.*);

    integer launches;
    task automatic tick;
        begin
            #5 clk = 1;
            #5 clk = 0;
            #1;
            if (start) launches = launches + 1;
        end
    endtask

    task automatic send_addr(input [31:0] addr);
        begin
            if (s_axil_awready !== 1) $fatal(1, "AW blocked");
            s_axil_awaddr = addr;
            s_axil_awvalid = 1;
            tick();
            s_axil_awvalid = 0;
            s_axil_awaddr = 'x;
        end
    endtask

    task automatic send_data(input [31:0] data, input [3:0] mask);
        begin
            if (s_axil_wready !== 1) $fatal(1, "W blocked");
            s_axil_wdata = data;
            s_axil_wstrb = mask;
            s_axil_wvalid = 1;
            tick();
            s_axil_wvalid = 0;
            s_axil_wdata = 'x;
            s_axil_wstrb = 'x;
        end
    endtask

    task automatic response(input [1:0] code);
        begin
            tick();
            repeat (3) begin
                if ({s_axil_bvalid, s_axil_bresp} !== {1'b1, code})
                    $fatal(1, "B response mismatch at %0t", $time);
                if ({s_axil_awready, s_axil_wready} !== 2'b00)
                    $fatal(1, "Accepted extra write while B stalled");
                tick();
            end
            s_axil_bready = 1;
            tick();
            s_axil_bready = 0;
            if (s_axil_bvalid !== 0) $fatal(1, "BVALID stuck");
        end
    endtask

    task automatic write_word(input [31:0] addr, input [31:0] data, input [1:0] code);
        begin
            send_addr(addr);
            tick();
            if ({s_axil_bvalid, s_axil_awready} !== 0) $fatal(1, "Lost AW");
            send_data(data, 4'hf);
            response(code);
        end
    endtask

    task automatic read_request(input [31:0] addr);
        begin
            if (s_axil_arready !== 1) $fatal(1, "AR blocked");
            s_axil_araddr = addr;
            s_axil_arvalid = 1;
            tick();
            s_axil_arvalid = 0;
            s_axil_araddr = 'x;
        end
    endtask

    task automatic check_read(input [31:0] data, input [1:0] code);
        begin
            repeat (3) begin
                if ({s_axil_rvalid, s_axil_rresp, s_axil_rdata} !== {1'b1, code, data})
                    $fatal(1, "R response %h expected %h at %0t", s_axil_rdata, data, $time);
                if (s_axil_arready !== 0) $fatal(1, "AR accepted while R stalled");
                tick();
            end
            s_axil_rready = 1;
            tick();
            s_axil_rready = 0;
            if (s_axil_rvalid !== 0) $fatal(1, "RVALID stuck");
        end
    endtask

    task automatic status(input [31:0] value);
        begin
            read_request(4);
            check_read(value, OKAY);
        end
    endtask

    initial begin
        clk = 0;
        rst = 1;
        launches = 0;
        core_present = 0;
        done = 0;
        fault = 0;
        s_axil_awvalid = 0;
        s_axil_wvalid = 0;
        s_axil_arvalid = 0;
        s_axil_bready = 0;
        s_axil_rready = 0;
        tick();
        rst = 0;
        status(0);
        write_word(0, 1, OKAY);
        status('h14);   // No multiply core installed.
        write_word(0, 2, OKAY);
        status(0);
        core_present = 1;

        write_word('h08, 'h11223344, OKAY);
        send_data('haabbccdd, 4'b0101);
        tick();
        if ({s_axil_bvalid, s_axil_wready} !== 0) $fatal(1, "Lost W");
        send_addr('h08);
        response(OKAY);
        read_request('h08);
        check_read('h11bb33dd, OKAY);
        write_word('h0c, 1, OKAY);
        write_word('h10, 2, OKAY);
        write_word('h14, 3, OKAY);
        write_word('h18, 4, OKAY);
        write_word('h1c, 5, OKAY);
        write_word('h20, 6, OKAY);
        write_word('h24, 7, OKAY);
        write_word('h28, 8, OKAY);
        if (a_addr !== 64'h1_11bb33dd || b_addr !== 64'h3_00000002 ||
            c_addr !== 64'h5_00000004 || {m,n,k} !== {32'd6,32'd7,32'd8})
            $fatal(1, "Wrong register mapping");

        write_word('h30, 0, SLVERR);
        read_request('h30);
        check_read({CORE[7:0],B_BITS[7:0],8'd16,A_BITS[7:0]}, OKAY);
        read_request('h2c);
        check_read(0, OKAY);
        write_word('h2c, 32'hffff_ffff, OKAY);
        read_request('h2c);
        check_read(63, OKAY);
        send_data(0, 4'b1110);
        send_addr('h2c);
        response(OKAY);
        if (wide_out !== 1) $fatal(1, "Masked FLAGS write changed output width");
        write_word('h2c, 32'hffff_fffe, OKAY);
        if (wide_out !== 0) $fatal(1, "FLAGS did not clear");
        write_word('h2c, 1, OKAY);

        write_word(4, 1, SLVERR);
        write_word('h21, 1, SLVERR);
        write_word('h10020, 1, SLVERR);
        read_request('h34);
        check_read(0, SLVERR);
        send_data(1, 4'b1110);
        send_addr(0);
        response(OKAY);
        if (launches != 0) $fatal(1, "Spurious START");

        // Both channels on the same edge. A stalled B must not replay START.
        s_axil_awaddr = 0;
        s_axil_wdata = 1;
        s_axil_wstrb = 4'hf;
        s_axil_awvalid = 1;
        s_axil_wvalid = 1;
        tick();
        s_axil_awvalid = 0;
        s_axil_wvalid = 0;
        response(OKAY);
        status('h09);
        write_word(0, 1, SLVERR);
        write_word('h20, 9, SLVERR);
        write_word('h2c, 0, SLVERR);
        if (launches != 1 || m !== 6 || wide_out !== 1) $fatal(1, "Job changed while busy");

        // Complete while a read is stalled and a write is half received.
        read_request(4);
        send_addr('h24);
        done = 1;
        tick();
        done = 0;
        send_data(9, 4'hf);
        response(SLVERR);
        if (n !== 7) $fatal(1, "Busy write leaked past completion");
        check_read('h09, OKAY);
        status('h0a);
        write_word(0, 1, OKAY);
        status('h09);
        done = 1;
        fault = 4'd5;
        tick();
        done = 0;
        fault = 0;
        status('h5c);
        write_word(0, 2, OKAY);
        status('h08);
        if (launches != 2) $fatal(1, "Unexpected START count");

        write_word(0, 1, OKAY);
        send_data(1, 4'hf);
        rst = 1;
        tick();
        rst = 0;
        if ({busy, start, s_axil_bvalid, s_axil_rvalid, m, n, k, wide_out} !== 0)
            $fatal(1, "Reset failed");
        status('h08);
        write_word('h28, 37, OKAY);
        if (k !== 37) $fatal(1, "Stale W survived reset");
        $display("PASS: matrix register map, AXI channel order, stalls, locks and status");
        $finish;
    end
endmodule

`default_nettype wire
