`timescale 1ns/1ps
`default_nettype none

// The address generator holds both sources until B transfers. A claims
// the input slot, so B must proceed even if the FIFO is now full.
// On panel hits the single B request reserves and advances together.
module matrix_scheduler #(
    parameter integer A_BITS = 8, B_BITS = 4, SLOT_BITS = 3
) (
    input  wire clk, rst, running, reuse_a,
    input  wire address_valid, space, ready,
    input  wire [SLOT_BITS-1:0] reserve_ptr,
    input  wire [63:0] src_a, src_b,
    output wire valid, push, advance,
    output wire [63:0] addr,
    output wire [2:0] beats, bank,
    output wire [SLOT_BITS-1:0] slot
);
    logic select_b;
    logic [SLOT_BITS-1:0] saved_slot;
    wire send_b = reuse_a || select_b;
    assign valid = running && address_valid && (space || select_b);
    assign push = valid && ready && !select_b;
    assign advance = valid && ready && send_b;
    assign addr = send_b ? src_b : src_a;
    assign beats = send_b ? B_BITS/2 : A_BITS/2;
    assign slot = select_b ? saved_slot : reserve_ptr;
    assign bank = send_b ? A_BITS/2 : 0;

    always_ff @(posedge clk) begin
        if (rst) select_b <= 0;
        else if (valid && ready) begin
            select_b <= !send_b;
            if (!send_b) saved_slot <= reserve_ptr;
        end
    end
endmodule

`default_nettype wire
