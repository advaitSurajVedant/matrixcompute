`timescale 1ns/1ps
`default_nettype none

// Simulation replacement for rtl/matrix_multiply.sv. It echoes the first
// and last pairs so the bus monitor can check packing without doing math.
module matrix_multiply (
    input wire clk, rst,
    output wire present,
    input wire in_valid,
    output wire in_ready,
    input wire [511:0] a_tile, b_tile,
    input wire first_k, last_k,
    output logic out_valid,
    input wire out_ready,
    output logic [2047:0] c_tile
);
    logic [1023:0] first_pair;
    logic expecting_first, stalled;
    logic [1025:0] held;
    logic [5:0] delay_cycles;
    logic [2:0] latency;
    wire [1023:0] pair = {b_tile, a_tile};
    assign present = 1;
    assign in_ready = !rst && delay_cycles == 0 && latency == 0 && !out_valid;

    always @(posedge clk) begin
        if (rst) begin
            out_valid <= 0;
            expecting_first <= 1;
            stalled <= 0;
            delay_cycles <= 61;
            latency <= 0;
        end else begin
            if (stalled && (in_valid !== 1 || {first_k,last_k,pair} !== held))
                $fatal(1, "Input changed while the mock was stalled");
            stalled <= in_valid && !in_ready;
            held <= {first_k,last_k,pair};

            if (delay_cycles != 0) delay_cycles <= delay_cycles - 1;
            if (in_valid && in_ready) begin
                if (first_k !== expecting_first) $fatal(1, "Unexpected first_k");
                expecting_first <= last_k;
                if (first_k) first_pair <= pair;
                if (last_k) begin
                    c_tile <= {pair, (first_k ? pair : first_pair)};
                    latency <= 5;
                end
                // Force the second bank to fill and stall the loader.
                delay_cycles <= 55;
            end
            if (latency != 0) begin
                latency <= latency - 1;
                if (latency == 1) out_valid <= 1;
            end
            if (out_valid && out_ready) out_valid <= 0;
        end
    end
endmodule

`default_nettype wire
