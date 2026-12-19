// Testbench classes. Compile after axi_pkg.sv and axi_if.sv, with +incdir to this folder.
package axi_tb_pkg;
  import axi_pkg::*;

  `include "axi_txn.sv"
  `include "axi_master_bfm.sv"
  `include "axi_monitor.sv"
  `include "axi_cov.sv"
  `include "scoreboard.sv"

endpackage
