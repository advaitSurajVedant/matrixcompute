`timescale 1ns/1ps
`include "common_base_test.svh"

module matrix_smoke;
    import tb_type_defines_pkg::*;

    localparam longint unsigned A = 'h1000, B = 'h1100, C = 'h1180;

    function automatic int read_c(input int lane);
        for (int i = 0; i < 4; i++)
            read_c[8*i +: 8] = tb.hm_get_byte(C + lane*4 + i);
    endfunction

    initial begin
        #1ms;
        $fatal(1, "Timeout waiting for the F2 matrix test");
    end

    initial begin
        logic [63:0] status;
        tb.power_up(.clk_recipe_a(ClockRecipe::A0));
        #500ns;
        for (int i = 0; i < 384; i++) tb.hm_put_byte(A + i, 0);

        tb.hm_put_byte(A +  0,  1);
        tb.hm_put_byte(A +  1, -2);
        tb.hm_put_byte(A +  2,  3);
        tb.hm_put_byte(A + 16,  4);
        tb.hm_put_byte(A + 17, -5);
        tb.hm_put_byte(A + 18,  6);
        tb.hm_put_byte(B +  0, 8'he1);
        tb.hm_put_byte(B +  8, 8'h43);
        tb.hm_put_byte(B + 16, 8'ha5);

        tb.poke_ocl(.addr('h08), .data(A[31:0]));
        tb.poke_ocl(.addr('h0c), .data(0));
        tb.poke_ocl(.addr('h10), .data(B[31:0]));
        tb.poke_ocl(.addr('h14), .data(0));
        tb.poke_ocl(.addr('h18), .data(C[31:0]));
        tb.poke_ocl(.addr('h1c), .data(0));
        tb.poke_ocl(.addr('h20), .data(2));
        tb.poke_ocl(.addr('h24), .data(2));
        tb.poke_ocl(.addr('h28), .data(3));
        tb.poke_ocl(.addr('h2c), .data(1));
        tb.poke_ocl(.addr('h00), .data(1));
        do begin
            #100ns;
            tb.peek_ocl(.addr('h04), .data(status));
        end while (status[2:1] === 2'b00);

        if (status[3:0] !== 4'b1010)
            $fatal(1, "Unexpected status %h", status);
        $display("C = [[%0d,%0d],[%0d,%0d]]", read_c(0), read_c(1), read_c(16), read_c(17));
        if (read_c(0) != 10 || read_c(1) != -28 || read_c(16) != 19 || read_c(17) != -64)
            $fatal(1, "Incorrect PCIM readback");

        tb.power_down();
        report_pass_fail_status();
        $finish;
    end
endmodule
