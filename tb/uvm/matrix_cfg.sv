`ifndef MATRIX_CORE
  `define MATRIX_CORE 0
`endif
`ifndef MATRIX_A_BITS
  `define MATRIX_A_BITS 8
`endif
`ifndef MATRIX_B_BITS
  `define MATRIX_B_BITS 4
`endif
`ifndef MATRIX_ROWS
  `define MATRIX_ROWS 16
`endif

// Shared build parameters keep the DUT ports and the UVM tile types in sync.
package matrix_cfg;
    localparam int CORE   = `MATRIX_CORE;
    localparam int A_BITS = `MATRIX_A_BITS;
    localparam int B_BITS = `MATRIX_B_BITS;
    localparam int ROWS   = `MATRIX_ROWS;
    localparam int SIDE   = 16;
    localparam int LANES  = SIDE * SIDE;
    typedef logic [LANES*A_BITS-1:0] a_tile_t;
    typedef logic [LANES*B_BITS-1:0] b_tile_t;
    typedef logic [LANES*32-1:0] c_tile_t;
endpackage
