// The driver and monitor share these DUT pins. Check that stalled transfers stay
// stable and that a reset clears any pending result on the next clock.
interface matrix_if(input logic clk);
    import matrix_cfg::*;

    logic rst = 1, in_valid = 0, out_ready = 0;
    logic present, in_ready, out_valid;
    logic first_k, last_k, wide_out;
    logic [4:0] valid_k, shift;
    a_tile_t a_tile;
    b_tile_t b_tile;
    c_tile_t c_tile;

    hold_pair: assert property (@(posedge clk) disable iff (rst)
        in_valid && !in_ready |=> in_valid &&
        $stable({a_tile, b_tile, first_k, last_k, valid_k, wide_out, shift}))
        else $fatal(1, "Stalled input changed");

    hold_result: assert property (@(posedge clk) disable iff (rst)
        out_valid && !out_ready |=> out_valid && $stable(c_tile))
        else $fatal(1, "Stalled output changed");

    flush: assert property (@(posedge clk) rst |=> !out_valid)
        else $fatal(1, "Reset failed to flush output");
endinterface
