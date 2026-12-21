`timescale 1ns/1ps
`default_nettype none

// Exercise descriptor limits without allocating memory or starting the DMA.
module tb_matrix_descriptor #(parameter integer A_BITS=8, B_BITS=4);
    localparam [31:0] LIMIT = 2147483647 / (1 << (A_BITS+B_BITS-2));
    localparam [31:0] HUGE = 32'hffff_ffff;
    localparam [63:0] A_BYTES = 32*A_BITS, B_BYTES = 32*B_BITS;
    localparam [63:0] PLACE_B = 64'h4000_0000_0000_0000;
    localparam [63:0] PLACE_C = 64'h8000_0000_0000_0000;
    logic [31:0] m,n,k;
    logic [63:0] a_addr,b_addr,c_addr;
    logic wide_out;
    wire [28:0] rows,cols,depth;
    wire [63:0] a_stride,b_stride;
    wire [3:0] fault;
    integer cases = 0;

    matrix_descriptor #(.A_BITS(A_BITS), .B_BITS(B_BITS)) dut (.*);

    task automatic check(input [31:0] mm,nn,kk, input [63:0] a,b,c,
                         input wide, input [3:0] expected);
        logic [63:0] nr,nc,nd;
        begin
            m=mm; n=nn; k=kk;
            a_addr=a; b_addr=b; c_addr=c; wide_out=wide;
            #1;
            nr=(64'd15+mm)/16;
            nc=(64'd15+nn)/16;
            nd=(64'd15+kk)/16;
            cases=cases+1;
            if (rows !== nr || cols !== nc || depth !== nd ||
                a_stride !== nd*A_BYTES || b_stride !== nc*B_BYTES ||
                fault !== expected)
                $fatal(1, "case %0d M=%0d N=%0d K=%0d fault=%0d expected=%0d rows=%0d cols=%0d depth=%0d strides=%h/%h",
                       cases,m,n,k,fault,expected,rows,cols,depth,a_stride,b_stride);
        end
    endtask

    initial begin
        check(0,1,1,0,PLACE_B,PLACE_C,0,2);
        check(1,0,HUGE,1,2,3,1,2);
        check(1,1,0,0,0,0,0,2);
        check(1,1,LIMIT+1,0,PLACE_B,PLACE_C,0,7);
        check(HUGE,HUGE,HUGE,1,2,3,1,7);
        check(HUGE,HUGE,LIMIT,1,2,3,1,3);
        check(HUGE,HUGE,LIMIT,0,PLACE_B,PLACE_C,1,4);
        check(HUGE,17,LIMIT,0,PLACE_B,PLACE_C,1,0);
        check(17,HUGE-1,LIMIT,0,PLACE_B,PLACE_C,0,0);
        // Include the top bit of the tile count in both end addresses.
        check(1,1,LIMIT,0,PLACE_B,((LIMIT+15)/16)*A_BYTES-64,1,4);
        check(1,1,LIMIT,PLACE_B,0,((LIMIT+15)/16)*B_BYTES-64,1,4);
        // Read-only aliasing, adjacency on either side and one-beat overlaps.
        check(16,16,16,0,0,A_BYTES+B_BYTES,0,0);
        check(1,1,1,0,PLACE_B,A_BYTES,1,0);
        check(1,1,1,PLACE_B,0,B_BYTES,1,0);
        check(1,1,1,1024,PLACE_B,0,1,0);
        check(1,1,1,960,PLACE_B,0,1,4);
        check(1,1,1,PLACE_B,A_BYTES-64,0,0,4);
        // Last byte exactly 2^64-1, then overrun by one beat.
        check(1,1,1,-A_BYTES,0,PLACE_C,1,0);
        check(1,1,1,64'd64-A_BYTES,0,PLACE_C,1,4);
        check(1,1,1,0,64'd64-B_BYTES,PLACE_C,1,4);
        check(1,1,1,0,PLACE_B,-64'd1024,1,0);
        check(1,1,1,0,PLACE_B,-64'd960,1,4);
        $display("PASS A%0d B%0d descriptor %0d cases", A_BITS,B_BITS,cases);
        $finish;
    end
endmodule

`default_nettype wire
