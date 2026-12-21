`timescale 1ns/1ps

// Connect the selected matrix_multiply core to the UVM test through one
// virtual interface. The watchdog catches a missing handshake.
module tb_matrix_uvm;
    import uvm_pkg::*;
    import matrix_cfg::*;
    import matrix_uvm_pkg::*;

    bit clk;
    always #2 clk = !clk;
    matrix_if bus(clk);

    matrix_multiply #(
        .CORE(CORE), .A_BITS(A_BITS), .B_BITS(B_BITS), .ROWS(ROWS)
    ) dut (
        .clk(clk), .rst(bus.rst), .present(bus.present),
        .wide_out(bus.wide_out), .shift(bus.shift),
        .in_valid(bus.in_valid), .in_ready(bus.in_ready),
        .a_tile(bus.a_tile), .b_tile(bus.b_tile),
        .valid_rows(5'd16), .first_k(bus.first_k), .last_k(bus.last_k), .valid_k(bus.valid_k),
        .out_valid(bus.out_valid), .out_ready(bus.out_ready), .c_tile(bus.c_tile)
    );

    initial begin
        uvm_config_db#(virtual matrix_if)::set(null, "uvm_test_top.*", "bus", bus);
        run_test("matrix_test");
    end

    initial begin
        repeat (1_000_000) @(posedge clk);
        $fatal(1, "UVM timeout");
    end
endmodule
