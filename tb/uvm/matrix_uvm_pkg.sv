`include "uvm_macros.svh"

package matrix_uvm_pkg;
    import uvm_pkg::*;
    import matrix_cfg::*;

    `include "matrix_item.svh"
    `include "matrix_sequence.svh"
    `include "matrix_driver.svh"
    `include "matrix_monitor.svh"
    `include "matrix_scoreboard.svh"
    `include "matrix_test.svh"
endpackage
