// -----------------------------------------------------------------------------
// Tests: each configures traffic, runs both masters concurrently, then drains
// until every issued transaction has completed.
// -----------------------------------------------------------------------------
class axi_base_test extends uvm_test;
  `uvm_component_utils(axi_base_test)
  axi_env  env;
  axi_cfg  cfg;
  virtual axi_if      mvif[NM];
  virtual xbar_dbg_if dvif;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  virtual function void configure(); endfunction

  function void build_phase(uvm_phase phase);
    cfg = axi_cfg::type_id::create("cfg");
    configure();
    cfg.apply_plusargs();
    uvm_config_db#(axi_cfg)::set(this, "*", "cfg", cfg);
    for (int m = 0; m < NM; m++)
      if (!uvm_config_db#(virtual axi_if)::get(this, "", $sformatf("m%0d_vif", m), mvif[m])) `uvm_fatal("TEST", "no vif")
    if (!uvm_config_db#(virtual xbar_dbg_if)::get(this, "", "dbg_vif", dvif)) `uvm_fatal("TEST", "no dbg vif")
    env = axi_env::type_id::create("env", this);
  endfunction

  function bit idle();
    for (int m = 0; m < NM; m++)
      if (env.mst[m].drv.outstanding != 0 || env.mst[m].drv.awq.size() || env.mst[m].drv.arq.size()) return 0;
    return 1;
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    dvif.slv_stall = 7'(cfg.slv_stall);
    dvif.slv_aw_cap = 4'(cfg.slv_aw_cap);
    @(posedge dvif.rst_n);
    for (int m = 0; m < NM; m++) begin
      automatic int mm = m;
      fork begin
        axi_traffic_seq s = axi_traffic_seq::type_id::create($sformatf("seq%0d", mm));
        s.cfg = cfg; s.vif = mvif[mm]; s.m = mm;
        s.start(env.mst[mm].sqr);
      end join_none
    end
    wait fork;
    fork
      while (!idle()) @(posedge dvif.clk);
      begin
        repeat (100000) @(posedge dvif.clk);
        `uvm_error("TEST", "transactions still outstanding 100000 cycles after the last request")
      end
    join_any
    disable fork;
    repeat (50) @(posedge dvif.clk);
    phase.drop_objection(this);
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errors = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errors == 0) `uvm_info("TEST", "*** TEST PASSED ***", UVM_NONE)
    else `uvm_info("TEST", $sformatf("*** TEST FAILED (%0d errors) ***", errors), UVM_NONE)
  endfunction
endclass

// mixed reads/writes, all IDs, both slaves, a few unmapped
class axi_random_test extends axi_base_test;
  `uvm_component_utils(axi_random_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
endclass

// two IDs only: constant same-ID reuse and cross-slave ID hazards
class axi_same_id_test extends axi_base_test;
  `uvm_component_utils(axi_same_id_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure(); cfg.n_ids = 2; cfg.max_len = 7; endfunction
endclass

// many short transactions on distinct IDs with deep pipelines: out-of-order
// responses from both slaves
class axi_ooo_test extends axi_base_test;
  `uvm_component_utils(axi_ooo_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.max_out = 12; cfg.max_len = 3; cfg.slv_stall = 40; cfg.fixed_pct = 0; cfg.wrap_pct = 0;
    cfg.n_txn = 400;
  endfunction
endclass

// FIXED / WRAP / long INCR, narrow and unaligned transfers, sparse strobes
class axi_burst_test extends axi_base_test;
  `uvm_component_utils(axi_burst_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.fixed_pct = 25; cfg.wrap_pct = 35; cfg.narrow_pct = 45; cfg.unalign_pct = 40;
    cfg.max_len = 63; cfg.n_txn = 250; cfg.early_w = 1;
  endfunction
endclass

// heavy unmapped traffic interleaved with real accesses
class axi_decerr_test extends axi_base_test;
  `uvm_component_utils(axi_decerr_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure(); cfg.decerr_pct = 40; endfunction
endclass

// slow masters and slow slaves: VALID gaps, READY throttling everywhere;
// masters raise WVALID before their AW is accepted
class axi_backpressure_test extends axi_base_test;
  `uvm_component_utils(axi_backpressure_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.bready_pct = 30; cfg.rready_pct = 30; cfg.gap_pct = 40; cfg.slv_stall = 80; cfg.n_txn = 200;
    cfg.early_w = 1;
  endfunction
endclass

// both masters hammer one slave: arbitration fairness and contention
class axi_hotspot_test extends axi_base_test;
  `uvm_component_utils(axi_hotspot_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure(); cfg.slv_pref = 1; cfg.max_len = 15; endfunction
endclass

// The write-deadlock pattern: master 0 writes mem0, mem1, mem0, ... while
// master 1 writes mem1, mem0, mem1, ..., with slow slave AW acceptance so the
// crossbar's AW queues fill and the slaves can pick AWs in opposite orders.
// The slaves accept one write at a time (write acceptance capability 1).
// Passes on the shipped crossbar. On a W_DEADLOCK_SAFE=0 build the
// bounded-liveness SVA reports the deadlock.
class axi_deadlock_test extends axi_base_test;
  `uvm_component_utils(axi_deadlock_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.deadlock_pattern = 1; cfg.slv_aw_cap = 1; cfg.slv_stall = 48; cfg.gap_pct = 0; cfg.max_out = 8; cfg.n_txn = 400;
  endfunction
endclass

// long mixed run with every feature enabled
class axi_full_test extends axi_base_test;
  `uvm_component_utils(axi_full_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void configure();
    cfg.n_txn = 1500; cfg.n_ids = 6; cfg.decerr_pct = 6; cfg.slv_stall = 32;
    cfg.fixed_pct = 15; cfg.wrap_pct = 20; cfg.narrow_pct = 30; cfg.unalign_pct = 20;
  endfunction
endclass
