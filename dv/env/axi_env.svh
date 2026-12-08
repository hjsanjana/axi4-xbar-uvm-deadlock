// -----------------------------------------------------------------------------
// AXI4 crossbar verification environment
//
//   axi_master_agent : sequencer + pipelined driver (independent AW/W/B/AR/R
//                      threads, up to max_out transactions in flight, random
//                      VALID gaps and READY back-pressure) + monitor
//   axi_monitor      : passive; one per master port and one per slave port.
//                      Rebuilds whole transactions (AW+W+B, AR+R) and flags
//                      responses that come back out of issue order
//   axi_scoreboard   : routing  - every request appears on the slave its
//                                 address decodes to, with the master index
//                                 prepended to its ID
//                      ordering - per (master, ID) responses pair up in order
//                                 between slave and master ports
//                      data     - byte-accurate memory model (write strobes,
//                                 narrow/unaligned/FIXED/WRAP bursts)
//                      DECERR   - unmapped addresses answered DECERR, never
//                                 reach a memory slave
//   axi_coverage     : burst/len/size/target/response, OOO completions, ID
//                      reuse, arbitration contention, hazard + W-order stalls
// -----------------------------------------------------------------------------
localparam int NM = 2;
localparam int NS = 2;
localparam int DECERR_T = NS;

function automatic int decode(bit [31:0] a);
  return (a[31:16] < NS) ? int'(a[31:16]) : DECERR_T;
endfunction

class axi_cfg extends uvm_object;
  `uvm_object_utils(axi_cfg)
  int unsigned n_txn       = 300;   // per master
  int unsigned wr_pct      = 50;
  int unsigned decerr_pct  = 4;
  int unsigned n_ids       = 16;    // IDs used: 0 .. n_ids-1
  int unsigned max_out     = 8;     // per master, reads + writes
  int unsigned max_len     = 63;    // INCR
  int unsigned narrow_pct  = 20;
  int unsigned unalign_pct = 10;
  int unsigned fixed_pct   = 10;
  int unsigned wrap_pct    = 15;
  int unsigned gap_pct     = 15;    // master VALID gaps
  int unsigned bready_pct  = 80;
  int unsigned rready_pct  = 80;
  int unsigned slv_stall   = 24;    // of 128
  int unsigned slv_aw_cap  = 8;     // slave write acceptance capability
  bit          early_w     = 0;     // raise WVALID without waiting for the AW handshake
  int          slv_pref    = -1;    // >=0: steer most traffic to this slave
  bit          deadlock_pattern = 0;
  function new(string name = "axi_cfg"); super.new(name); endfunction
  function void apply_plusargs();
    void'($value$plusargs("n_txn=%d", n_txn));
    void'($value$plusargs("stall=%d", slv_stall));
    void'($value$plusargs("max_out=%d", max_out));
  endfunction
endclass

// -----------------------------------------------------------------------------
class axi_item extends uvm_sequence_item;
  `uvm_object_utils(axi_item)
  bit          is_write;
  int          port;              // master or slave index of the observing port
  bit [7:0]    id;
  bit [31:0]   addr;
  bit [7:0]    len;
  bit [2:0]    size;
  bit [1:0]    burst;
  bit [31:0]   data[$];           // write data or read data
  bit [3:0]    strb[$];
  bit [1:0]    rresp[$];
  bit [1:0]    resp;              // B response
  bit          ooo;               // completed ahead of an older transaction
  bit          id_reuse;          // same ID already outstanding when issued
  bit          done;              // set by the driver at B / RLAST
  longint      t_issue, t_done;
  function new(string name = "axi_item"); super.new(name); endfunction

  function string key();
    return $sformatf("%s m%0d id%0h", is_write ? "W" : "R", id >> 4, id & 8'hF);
  endfunction
  function string convert2string();
    return $sformatf("%s id=%0h addr=%08h len=%0d size=%0d burst=%0d beats=%0d resp=%0d",
                     is_write ? "WR" : "RD", id, addr, len, size, burst, data.size(), resp);
  endfunction
  function bit same_req(axi_item o);
    return is_write == o.is_write && addr == o.addr && len == o.len && size == o.size && burst == o.burst;
  endfunction
endclass

// Reference burst address calculation, written separately from the RTL's
// axi_pkg::beat_addr so the model cannot share a bug with the design.
function automatic bit [31:0] model_addr(bit [31:0] start, bit [2:0] size, bit [7:0] len, bit [1:0] burst, int n);
  longint unsigned bytes = 1 << size, a = start;
  if (burst == 2'b00) return start;                                 // FIXED
  if (burst == 2'b10) begin                                         // WRAP
    longint unsigned span = bytes * (len + 1);
    longint unsigned base = (a / span) * span;
    return 32'(base + (a - base + n * bytes) % span);
  end
  return (n == 0) ? start : 32'((a / bytes) * bytes + n * bytes);   // INCR
endfunction

// byte lanes active on beat n (AXI4 A3.4)
function automatic bit [3:0] beat_lanes(bit [31:0] start, bit [2:0] size, bit [7:0] len, bit [1:0] burst,
                                        int n, output bit [31:0] a);
  int unsigned bytes = 1 << size;
  bit [31:0] lo;
  a  = model_addr(start, size, len, burst, n);
  lo = a & ~(bytes - 1);
  beat_lanes = 4'h0;
  for (int b = 0; b < 4; b++)
    if (b >= a[1:0] && b < lo[1:0] + bytes) beat_lanes[b] = 1'b1;
endfunction

// -----------------------------------------------------------------------------
typedef uvm_sequencer #(axi_item) axi_sequencer;

class axi_master_driver extends uvm_driver #(axi_item);
  `uvm_component_utils(axi_master_driver)
  virtual axi_if vif;
  axi_cfg cfg;
  axi_item awq[$], wq[$], arq[$];
  axi_item wpend[$], rpend[$];      // issued, waiting for B / R, issue order
  int unsigned outstanding;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task run_phase(uvm_phase phase);
    vif.mdrv.awvalid <= 0; vif.mdrv.wvalid <= 0; vif.mdrv.arvalid <= 0;
    vif.mdrv.bready <= 0; vif.mdrv.rready <= 0;
    @(vif.mdrv iff vif.mdrv.rst_n);
    fork aw_thread(); w_thread(); b_thread(); ar_thread(); r_thread(); join_none
    forever begin
      axi_item t;
      seq_item_port.get_next_item(t);
      while (outstanding >= cfg.max_out) @(vif.mdrv);
      outstanding++;
      if (t.is_write) begin
        awq.push_back(t);
        if (cfg.early_w) wq.push_back(t);   // W may lead AW (AXI4 allows either order)
      end else arq.push_back(t);
      seq_item_port.item_done();
    end
  endtask

  task aw_thread();
    forever begin
      axi_item t;
      while (awq.size() == 0) @(vif.mdrv);
      t = awq.pop_front();
      while ($urandom_range(99) < cfg.gap_pct) @(vif.mdrv);
      vif.mdrv.awvalid <= 1; vif.mdrv.awid <= t.id; vif.mdrv.awaddr <= t.addr;
      vif.mdrv.awlen <= t.len; vif.mdrv.awsize <= t.size; vif.mdrv.awburst <= t.burst;
      do @(vif.mdrv); while (!vif.mdrv.awready);
      vif.mdrv.awvalid <= 0;
      wpend.push_back(t);
      if (!cfg.early_w) wq.push_back(t);
    end
  endtask

  task w_thread();
    forever begin
      axi_item t;
      while (wq.size() == 0) @(vif.mdrv);
      t = wq.pop_front();
      foreach (t.data[i]) begin
        while ($urandom_range(99) < cfg.gap_pct) begin vif.mdrv.wvalid <= 0; @(vif.mdrv); end
        vif.mdrv.wvalid <= 1; vif.mdrv.wdata <= t.data[i]; vif.mdrv.wstrb <= t.strb[i];
        vif.mdrv.wlast <= (i == t.data.size() - 1);
        do @(vif.mdrv); while (!vif.mdrv.wready);
      end
      vif.mdrv.wvalid <= 0;
    end
  endtask

  task ar_thread();
    forever begin
      axi_item t;
      while (arq.size() == 0) @(vif.mdrv);
      t = arq.pop_front();
      while ($urandom_range(99) < cfg.gap_pct) @(vif.mdrv);
      vif.mdrv.arvalid <= 1; vif.mdrv.arid <= t.id; vif.mdrv.araddr <= t.addr;
      vif.mdrv.arlen <= t.len; vif.mdrv.arsize <= t.size; vif.mdrv.arburst <= t.burst;
      rpend.push_back(t);
      do @(vif.mdrv); while (!vif.mdrv.arready);
      vif.mdrv.arvalid <= 0;
    end
  endtask

  // complete the oldest pending transaction with this ID (AXI: in order per ID)
  function void complete(ref axi_item q[$], input bit [7:0] id);
    foreach (q[i]) if (q[i].id == id) begin
      q[i].done = 1; q.delete(i); outstanding--; return;
    end
    `uvm_error("DRV", $sformatf("response for id %0h with nothing outstanding", id))
  endfunction

  task b_thread();
    bit rdy = 0;
    forever begin
      @(vif.mdrv);
      if (rdy && vif.mdrv.bvalid) complete(wpend, vif.mdrv.bid);
      rdy = $urandom_range(99) < cfg.bready_pct;
      vif.mdrv.bready <= rdy;
    end
  endtask

  task r_thread();
    bit rdy = 0;
    forever begin
      @(vif.mdrv);
      if (rdy && vif.mdrv.rvalid && vif.mdrv.rlast) complete(rpend, vif.mdrv.rid);
      rdy = $urandom_range(99) < cfg.rready_pct;
      vif.mdrv.rready <= rdy;
    end
  endtask
endclass

// -----------------------------------------------------------------------------
class axi_monitor extends uvm_monitor;
  `uvm_component_utils(axi_monitor)
  virtual axi_if vif;
  int  port;
  bit  slave_side;
  uvm_analysis_port #(axi_item) req_ap;    // AW / AR accepted
  uvm_analysis_port #(axi_item) done_ap;   // B / RLAST accepted
  axi_item wdata_q[$];                     // AW accepted, W data incomplete (AW order)
  axi_item wout[$], rout[$];               // outstanding, issue order
  longint  cyc;
  int unsigned n_w, n_r, n_ooo_w, n_ooo_r;
  function new(string name, uvm_component parent);
    super.new(name, parent); req_ap = new("req_ap", this); done_ap = new("done_ap", this);
  endfunction

  function axi_item mk(bit wr, bit [7:0] id, bit [31:0] a, bit [7:0] l, bit [2:0] s, bit [1:0] b);
    axi_item t = axi_item::type_id::create("t");
    t.is_write = wr; t.port = port; t.id = id; t.addr = a; t.len = l; t.size = s; t.burst = b;
    t.t_issue = $time;
    return t;
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon);
      cyc++;
      if (!vif.mon.rst_n) continue;
      if (vif.mon.awvalid && vif.mon.awready) begin
        axi_item t = mk(1, vif.mon.awid, vif.mon.awaddr, vif.mon.awlen, vif.mon.awsize, vif.mon.awburst);
        foreach (wout[i]) if (wout[i].id == t.id) t.id_reuse = 1;
        wdata_q.push_back(t); wout.push_back(t);
        req_ap.write(t);
      end
      if (vif.mon.wvalid && vif.mon.wready && wdata_q.size() != 0) begin
        wdata_q[0].data.push_back(vif.mon.wdata);
        wdata_q[0].strb.push_back(vif.mon.wstrb);
        if (vif.mon.wlast) void'(wdata_q.pop_front());
      end
      if (vif.mon.bvalid && vif.mon.bready) begin
        foreach (wout[i]) if (wout[i].id == vif.mon.bid) begin
          axi_item t = wout[i];
          t.resp = vif.mon.bresp; t.ooo = (i != 0); t.t_done = $time;
          wout.delete(i);
          n_w++; n_ooo_w += t.ooo;
          done_ap.write(t);
          break;
        end
      end
      if (vif.mon.arvalid && vif.mon.arready) begin
        axi_item t = mk(0, vif.mon.arid, vif.mon.araddr, vif.mon.arlen, vif.mon.arsize, vif.mon.arburst);
        foreach (rout[i]) if (rout[i].id == t.id) t.id_reuse = 1;
        rout.push_back(t);
        req_ap.write(t);
      end
      if (vif.mon.rvalid && vif.mon.rready) begin
        foreach (rout[i]) if (rout[i].id == vif.mon.rid) begin
          axi_item t = rout[i];
          t.data.push_back(vif.mon.rdata); t.rresp.push_back(vif.mon.rresp);
          if (vif.mon.rlast) begin
            t.ooo = (i != 0); t.t_done = $time;
            rout.delete(i);
            n_r++; n_ooo_r += t.ooo;
            done_ap.write(t);
          end
          break;
        end
      end
    end
  endtask
endclass

// -----------------------------------------------------------------------------
class axi_master_agent extends uvm_agent;
  `uvm_component_utils(axi_master_agent)
  axi_sequencer     sqr;
  axi_master_driver drv;
  axi_monitor       mon;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    sqr = axi_sequencer::type_id::create("sqr", this);
    drv = axi_master_driver::type_id::create("drv", this);
    mon = axi_monitor::type_id::create("mon", this);
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass

// -----------------------------------------------------------------------------
// coverage
// -----------------------------------------------------------------------------
class axi_coverage extends uvm_object;
  `uvm_object_utils(axi_coverage)
  int kind_tgt;       // is_write * 4 + target (0, 1, 2 = DECERR)
  int burst_size;     // burst * 4 + size
  int len_bin;
  int master_bin;
  int ooo_bin;        // is_write * 2 + ooo
  int reuse_bin;      // is_write * 2 + id_reuse
  int resp_bin;       // is_write * 4 + resp
  int unalign;
  int xbar_ev;

  covergroup cg_txn;
    cp_kind_tgt: coverpoint kind_tgt { bins rd_s0 = {0}; bins rd_s1 = {1}; bins rd_decerr = {2};
                                       bins wr_s0 = {4}; bins wr_s1 = {5}; bins wr_decerr = {6}; }
    cp_burst_size: coverpoint burst_size {
      bins fixed_b = {0}; bins fixed_h = {1}; bins fixed_w = {2};
      bins incr_b  = {4}; bins incr_h  = {5}; bins incr_w  = {6};
      bins wrap_b  = {8}; bins wrap_h  = {9}; bins wrap_w  = {10};
    }
    cp_len: coverpoint len_bin { bins single = {0}; bins two = {1}; bins to4 = {2}; bins to8 = {3};
                                 bins to16 = {4}; bins to64 = {5}; }
    cp_master: coverpoint master_bin { bins m0 = {0}; bins m1 = {1}; }
    cp_unalign: coverpoint unalign { bins aligned = {0}; bins unaligned = {1}; }
  endgroup

  covergroup cg_order;
    cp_ooo:   coverpoint ooo_bin   { bins rd_inorder = {0}; bins rd_ooo = {1}; bins wr_inorder = {2}; bins wr_ooo = {3}; }
    cp_reuse: coverpoint reuse_bin { bins rd_new = {0}; bins rd_reuse = {1}; bins wr_new = {2}; bins wr_reuse = {3}; }
    cp_resp:  coverpoint resp_bin  { bins rd_okay = {0}; bins rd_decerr = {3}; bins wr_okay = {4}; bins wr_decerr = {7}; }
  endgroup

  covergroup cg_xbar;
    cp_ev: coverpoint xbar_ev {
      bins aw_contention = {0};   // both masters' AWs target one slave in the same cycle
      bins ar_contention = {1};
      bins aw_id_hazard  = {2};   // AW held: same ID outstanding at another slave
      bins ar_id_hazard  = {3};
      bins aw_w_order    = {4};   // AW held by the deadlock-avoidance rule
      bins b_contention  = {5};   // two slaves answer one master in the same cycle
      bins r_contention  = {6};
    }
  endgroup

  function new(string name = "axi_coverage");
    super.new(name);
    cg_txn = new(); cg_order = new(); cg_xbar = new();
  endfunction

  function void sample_txn(axi_item t);
    int n = t.len + 1;
    kind_tgt   = t.is_write * 4 + decode(t.addr);
    burst_size = t.burst * 4 + t.size;
    len_bin    = n == 1 ? 0 : n == 2 ? 1 : n <= 4 ? 2 : n <= 8 ? 3 : n <= 16 ? 4 : 5;
    master_bin = t.port;
    unalign    = (t.addr & ((1 << t.size) - 1)) != 0;
    ooo_bin    = t.is_write * 2 + t.ooo;
    reuse_bin  = t.is_write * 2 + t.id_reuse;
    resp_bin   = t.is_write * 4 + (t.is_write ? t.resp : t.rresp[0]);
    cg_txn.sample(); cg_order.sample();
  endfunction

  function void sample_ev(int e);
    xbar_ev = e; cg_xbar.sample();
  endfunction
endclass

class axi_xbar_watch extends uvm_component;
  `uvm_component_utils(axi_xbar_watch)
  virtual axi_if      mvif[NM];
  virtual axi_if      svif[NS];
  virtual xbar_dbg_if dvif;
  axi_coverage cov;
  int unsigned n_ev[7];
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void ev(int e); n_ev[e]++; cov.sample_ev(e); endfunction
  task run_phase(uvm_phase phase);
    forever begin
      @(dvif.mon);
      if (mvif[0].mon.awvalid && mvif[1].mon.awvalid &&
          decode(mvif[0].mon.awaddr) == decode(mvif[1].mon.awaddr)) ev(0);
      if (mvif[0].mon.arvalid && mvif[1].mon.arvalid &&
          decode(mvif[0].mon.araddr) == decode(mvif[1].mon.araddr)) ev(1);
      if (dvif.mon.aw_hazard != 0) ev(2);
      if (dvif.mon.ar_hazard != 0) ev(3);
      if (dvif.mon.aw_wblock != 0) ev(4);
      if (svif[0].mon.bvalid && svif[1].mon.bvalid && svif[0].mon.bid[4] == svif[1].mon.bid[4]) ev(5);
      if (svif[0].mon.rvalid && svif[1].mon.rvalid && svif[0].mon.rid[4] == svif[1].mon.rid[4]) ev(6);
    end
  endtask
endclass

// -----------------------------------------------------------------------------
// scoreboard
// -----------------------------------------------------------------------------
`uvm_analysis_imp_decl(_mreq)
`uvm_analysis_imp_decl(_mdone)
`uvm_analysis_imp_decl(_sreq)
`uvm_analysis_imp_decl(_sdone)

class axi_scoreboard extends uvm_component;
  `uvm_component_utils(axi_scoreboard)
  uvm_analysis_imp_mreq  #(axi_item, axi_scoreboard) mreq_imp;
  uvm_analysis_imp_mdone #(axi_item, axi_scoreboard) mdone_imp;
  uvm_analysis_imp_sreq  #(axi_item, axi_scoreboard) sreq_imp;
  uvm_analysis_imp_sdone #(axi_item, axi_scoreboard) sdone_imp;
  axi_coverage cov;

  bit [7:0] mem[bit [31:0]];             // reference memory (bytes), default 0
  // pairing lists per slave: master-side and slave-side, extended IDs
  axi_item req_m[NS][$], req_s[NS][$], done_m[NS][$], done_s[NS][$];
  int unsigned n_wr, n_rd, n_wbeats, n_rbeats, n_dec_w, n_dec_r, n_routed, n_paired;
  int unsigned n_bytes_chk, n_mism;
  function new(string name, uvm_component parent);
    super.new(name, parent);
    mreq_imp = new("mreq_imp", this); mdone_imp = new("mdone_imp", this);
    sreq_imp = new("sreq_imp", this); sdone_imp = new("sdone_imp", this);
  endfunction

  function void err(string id, string msg);
    n_mism++;
    `uvm_error(id, msg)
  endfunction

  // a master-side item as the slave should see it: master index in the ID MSBs
  function axi_item as_slave(axi_item t);
    axi_item x = axi_item::type_id::create("x");
    x.port = t.port;
    x.data = t.data; x.strb = t.strb; x.rresp = t.rresp;
    x.id = {t.port[3:0], t.id[3:0]};
    x.is_write = t.is_write; x.addr = t.addr; x.len = t.len; x.size = t.size; x.burst = t.burst;
    x.resp = t.resp; x.t_done = t.t_done;
    return x;
  endfunction

  // find the first item on the other side with the same direction and extended
  // ID; both sides must agree in per-(master, ID) order
  function bit pair(ref axi_item mine[$], ref axi_item other[$], input axi_item t, output axi_item hit);
    foreach (other[i]) if (other[i].is_write == t.is_write && other[i].id == t.id) begin
      hit = other[i]; other.delete(i); return 1;
    end
    mine.push_back(t);
    return 0;
  endfunction

  function void check_req(axi_item m, axi_item s, int slv);
    n_routed++;
    if (!m.same_req(s))
      err("ROUTE", $sformatf("slave %0d got [%s], master issued [%s]", slv, s.convert2string(), m.convert2string()));
  endfunction

  function void check_done(axi_item m, axi_item s, int slv);
    n_paired++;
    if (!m.same_req(s)) begin
      err("ORDER", $sformatf("response order broken at slave %0d: master completed [%s] but slave answered [%s]",
                             slv, m.convert2string(), s.convert2string()));
      return;
    end
    // B and R pass through the crossbar combinationally: the slave-side and
    // master-side handshakes of one response happen in the same cycle
    if (m.t_done != s.t_done)
      err("ORDER", $sformatf("%s [%s]: completed at the slave at %0t but at the master at %0t; responses were reordered",
                             m.key(), m.convert2string(), s.t_done, m.t_done));
    if (m.data.size() != s.data.size())
      err("DATA", $sformatf("%s: %0d beats at master, %0d at slave", m.key(), m.data.size(), s.data.size()));
    else foreach (m.data[i])
      if (m.data[i] !== s.data[i] || (m.is_write && m.strb[i] !== s.strb[i]))
        err("DATA", $sformatf("%s beat %0d: master %08h/%h, slave %08h/%h", m.key(), i,
                              m.data[i], m.is_write ? m.strb[i] : 4'h0, s.data[i], m.is_write ? s.strb[i] : 4'h0));
    if (m.is_write && m.resp != s.resp)
      err("RESP", $sformatf("%s: BRESP %0d at slave, %0d at master", m.key(), s.resp, m.resp));
  endfunction

  function void write_mreq(axi_item t);
    int slv = decode(t.addr);
    axi_item x, hit;
    if (slv == DECERR_T) return;
    x = as_slave(t);
    if (pair(req_m[slv], req_s[slv], x, hit)) check_req(x, hit, slv);
  endfunction

  function void write_sreq(axi_item t);
    axi_item hit;
    if (decode(t.addr) != t.port)
      err("ROUTE", $sformatf("slave %0d received [%s], which decodes to target %0d", t.port, t.convert2string(), decode(t.addr)));
    if (t.id[7:4] >= NM)
      err("ROUTE", $sformatf("slave %0d received ID %0h with no such master", t.port, t.id));
    if (pair(req_s[t.port], req_m[t.port], t, hit)) check_req(hit, t, t.port);
  endfunction

  function void write_sdone(axi_item t);
    axi_item hit;
    if (pair(done_s[t.port], done_m[t.port], t, hit)) check_done(hit, t, t.port);
  endfunction

  function void write_mdone(axi_item t);
    int slv = decode(t.addr);
    int nb  = t.len + 1;
    cov.sample_txn(t);
    if (t.is_write) begin n_wr++; n_wbeats += t.data.size(); end
    else            begin n_rd++; n_rbeats += t.data.size(); end
    if (t.data.size() != nb)
      err("BEATS", $sformatf("%s: %0d beats, expected %0d", t.convert2string(), t.data.size(), nb));
    if (slv == DECERR_T) begin
      if (t.is_write) begin
        n_dec_w++;
        if (t.resp != axi_pkg::RESP_DECERR) err("DECERR", $sformatf("unmapped %s: BRESP %0d", t.convert2string(), t.resp));
      end else begin
        n_dec_r++;
        foreach (t.rresp[i]) if (t.rresp[i] != axi_pkg::RESP_DECERR)
          err("DECERR", $sformatf("unmapped %s: beat %0d RRESP %0d", t.convert2string(), i, t.rresp[i]));
      end
      return;
    end
    begin
      axi_item x = as_slave(t), hit;
      if (pair(done_m[slv], done_s[slv], x, hit)) check_done(x, hit, slv);
    end
    if (t.is_write) begin
      if (t.resp != axi_pkg::RESP_OKAY) err("RESP", $sformatf("%s: BRESP %0d", t.convert2string(), t.resp));
      else foreach (t.data[i]) begin
        bit [31:0] a;
        bit [3:0]  ln = beat_lanes(t.addr, t.size, t.len, t.burst, i, a);
        for (int b = 0; b < 4; b++)
          if (ln[b] && t.strb[i][b]) mem[{a[31:2], 2'(b)}] = t.data[i][8*b +: 8];
          else if (!ln[b] && t.strb[i][b])
            err("STRB", $sformatf("%s beat %0d: WSTRB lane %0d outside the transfer", t.convert2string(), i, b));
      end
    end else begin
      foreach (t.data[i]) begin
        bit [31:0] a;
        bit [3:0]  ln = beat_lanes(t.addr, t.size, t.len, t.burst, i, a);
        if (t.rresp[i] != axi_pkg::RESP_OKAY) err("RESP", $sformatf("%s beat %0d: RRESP %0d", t.convert2string(), i, t.rresp[i]));
        for (int b = 0; b < 4; b++) if (ln[b]) begin
          bit [31:0] ba  = {a[31:2], 2'(b)};
          bit [7:0]  exp = mem.exists(ba) ? mem[ba] : 8'h00;
          n_bytes_chk++;
          if (t.data[i][8*b +: 8] !== exp)
            err("DATA", $sformatf("%s beat %0d byte %08h: read %02h, expected %02h",
                                  t.convert2string(), i, ba, t.data[i][8*b +: 8], exp));
        end
      end
    end
  endfunction

  function void check_phase(uvm_phase phase);
    for (int s = 0; s < NS; s++) begin
      if (req_m[s].size() || req_s[s].size())
        err("LOST", $sformatf("slave %0d: %0d requests never arrived, %0d arrived unasked",
                              s, req_m[s].size(), req_s[s].size()));
      if (done_m[s].size() || done_s[s].size())
        err("LOST", $sformatf("slave %0d: %0d completions unmatched at master, %0d at slave",
                              s, done_m[s].size(), done_s[s].size()));
    end
  endfunction
endclass

// -----------------------------------------------------------------------------
class axi_env extends uvm_env;
  `uvm_component_utils(axi_env)
  axi_master_agent mst[NM];
  axi_monitor      smon[NS];
  axi_scoreboard   sb;
  axi_xbar_watch   watch;
  axi_coverage     cov;
  axi_cfg          cfg;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    if (!uvm_config_db#(axi_cfg)::get(this, "", "cfg", cfg)) `uvm_fatal("ENV", "no cfg")
    cov = axi_coverage::type_id::create("cov");
    for (int m = 0; m < NM; m++) mst[m] = axi_master_agent::type_id::create($sformatf("m%0d", m), this);
    for (int s = 0; s < NS; s++) smon[s] = axi_monitor::type_id::create($sformatf("s%0d_mon", s), this);
    sb    = axi_scoreboard::type_id::create("sb", this);
    watch = axi_xbar_watch::type_id::create("watch", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    virtual axi_if v;
    sb.cov = cov; watch.cov = cov;
    for (int m = 0; m < NM; m++) begin
      if (!uvm_config_db#(virtual axi_if)::get(this, "", $sformatf("m%0d_vif", m), v)) `uvm_fatal("ENV", "no master vif")
      mst[m].drv.vif = v; mst[m].drv.cfg = cfg;
      mst[m].mon.vif = v; mst[m].mon.port = m;
      watch.mvif[m] = v;
      mst[m].mon.req_ap.connect(sb.mreq_imp);
      mst[m].mon.done_ap.connect(sb.mdone_imp);
    end
    for (int s = 0; s < NS; s++) begin
      if (!uvm_config_db#(virtual axi_if)::get(this, "", $sformatf("s%0d_vif", s), v)) `uvm_fatal("ENV", "no slave vif")
      smon[s].vif = v; smon[s].port = s; smon[s].slave_side = 1;
      watch.svif[s] = v;
      smon[s].req_ap.connect(sb.sreq_imp);
      smon[s].done_ap.connect(sb.sdone_imp);
    end
    if (!uvm_config_db#(virtual xbar_dbg_if)::get(this, "", "dbg_vif", watch.dvif)) `uvm_fatal("ENV", "no dbg vif")
  endfunction

  function void report_phase(uvm_phase phase);
    int unsigned ooo_w = 0, ooo_r = 0;
    for (int m = 0; m < NM; m++) begin ooo_w += mst[m].mon.n_ooo_w; ooo_r += mst[m].mon.n_ooo_r; end
    `uvm_info("SB", $sformatf("[SB] %0d writes (%0d beats) + %0d reads (%0d beats) checked; %0d bytes compared; DECERR %0d wr / %0d rd; routed %0d, paired %0d; out-of-order %0d wr / %0d rd; stall cycles: id-hazard aw %0d ar %0d, w-order %0d; contention cycles aw %0d ar %0d b %0d r %0d; %0d mismatches",
                               sb.n_wr, sb.n_wbeats, sb.n_rd, sb.n_rbeats, sb.n_bytes_chk, sb.n_dec_w, sb.n_dec_r,
                               sb.n_routed, sb.n_paired, ooo_w, ooo_r, watch.n_ev[2], watch.n_ev[3], watch.n_ev[4],
                               watch.n_ev[0], watch.n_ev[1], watch.n_ev[5], watch.n_ev[6], sb.n_mism), UVM_NONE)
    `uvm_info("COV", $sformatf("coverage: transactions %0.1f%%, ordering %0.1f%%, crossbar events %0.1f%%",
                               cov.cg_txn.get_coverage(), cov.cg_order.get_coverage(), cov.cg_xbar.get_coverage()), UVM_NONE)
  endfunction
endclass
