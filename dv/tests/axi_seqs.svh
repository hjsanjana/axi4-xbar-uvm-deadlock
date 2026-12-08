// -----------------------------------------------------------------------------
// axi_traffic_seq: legal AXI4 traffic for one master.
//
// Every master owns a 32 KiB window in each target (mem0, mem1, unmapped),
// split into 256-byte slots. A new transaction takes a slot whose previous
// transaction has completed, so no two in-flight transactions ever overlap.
// That keeps the reference model exact without restricting ordering or
// concurrency. Reads prefer slots that were written before, so data checks
// mean something.
// -----------------------------------------------------------------------------
class axi_traffic_seq extends uvm_sequence #(axi_item);
  `uvm_object_utils(axi_traffic_seq)
  axi_cfg        cfg;
  virtual axi_if vif;
  int            m;                       // master index
  localparam int NSLOT = 128;
  axi_item slot_item[NS + 1][NSLOT];
  bit      written [NS + 1][NSLOT];
  function new(string name = "axi_traffic_seq"); super.new(name); endfunction

  function bit [31:0] slot_base(int tgt, int k);
    bit [31:0] region = (tgt == DECERR_T) ? 32'h0002_0000 : 32'(tgt) << 16;
    return region + 32'(m) * 32'h8000 + 32'(k) * 256;
  endfunction

  function bit slot_free(int tgt, int k);
    return slot_item[tgt][k] == null || slot_item[tgt][k].done;
  endfunction

  task automatic alloc(int tgt, bit prefer_written, output int k);
    forever begin
      for (int tries = 0; tries < 64; tries++) begin
        k = $urandom_range(NSLOT - 1);
        if (slot_free(tgt, k) && (!prefer_written || written[tgt][k] || tries > 48)) return;
      end
      @(vif.mdrv);
    end
  endtask

  function axi_item gen(bit wr, int tgt, int k, int i);
    axi_item t = axi_item::type_id::create("t");
    int unsigned r = $urandom_range(99), bytes, maxlen, off;
    t.is_write = wr;
    t.id = 8'($urandom_range(cfg.n_ids - 1));
    t.size = ($urandom_range(99) < cfg.narrow_pct) ? 3'($urandom_range(1)) : 3'd2;
    bytes  = 1 << t.size;
    if (r < cfg.fixed_pct) begin
      t.burst = axi_pkg::BURST_FIXED;
      t.len   = 8'($urandom_range(15));
      off     = $urandom_range(256 / bytes - 1) * bytes;
    end else if (r < cfg.fixed_pct + cfg.wrap_pct) begin
      int unsigned total;
      t.burst = axi_pkg::BURST_WRAP;
      case ($urandom_range(3)) 0: t.len = 1; 1: t.len = 3; 2: t.len = 7; default: t.len = 15; endcase
      total = bytes * (t.len + 1);
      off   = $urandom_range(256 / total - 1) * total + $urandom_range(t.len) * bytes;
    end else begin
      t.burst = axi_pkg::BURST_INCR;
      maxlen  = 256 / bytes - 1;
      if (maxlen > cfg.max_len) maxlen = cfg.max_len;
      t.len   = 8'($urandom_range(maxlen));
      off     = $urandom_range(256 / bytes - (t.len + 1)) * bytes;
      if (bytes > 1 && $urandom_range(99) < cfg.unalign_pct) off += $urandom_range(bytes - 1);
    end
    if (cfg.deadlock_pattern) begin
      // short word INCR writes; ID tied to the destination so the same-ID
      // rule never serialises them
      t.burst = axi_pkg::BURST_INCR; t.size = 3'd2; t.len = 8'($urandom_range(3));
      off = $urandom_range(256 / 4 - 4) * 4;
      t.id = 8'(tgt * 8 + (i / 2) % 8);
    end
    t.addr = slot_base(tgt, k) + off;
    if (wr) for (int b = 0; b <= t.len; b++) begin
      bit [31:0] a;
      bit [3:0]  ln = beat_lanes(t.addr, t.size, t.len, t.burst, b, a);
      t.data.push_back($urandom());
      t.strb.push_back(($urandom_range(99) < 70) ? ln : ln & 4'($urandom()));
    end
    return t;
  endfunction

  task body();
    for (int i = 0; i < cfg.n_txn; i++) begin
      bit wr; int tgt, k;
      axi_item t;
      if (cfg.deadlock_pattern) begin
        // writes only, destinations chosen at random per burst
        wr  = 1;
        tgt = $urandom_range(NS - 1);
      end else begin
        wr = $urandom_range(99) < cfg.wr_pct;
        if ($urandom_range(99) < cfg.decerr_pct) tgt = DECERR_T;
        else if (cfg.slv_pref >= 0 && $urandom_range(99) < 80) tgt = cfg.slv_pref;
        else tgt = $urandom_range(NS - 1);
      end
      alloc(tgt, !wr && $urandom_range(99) < 75, k);
      t = gen(wr, tgt, k, i);
      start_item(t);
      finish_item(t);
      slot_item[tgt][k] = t;
      if (wr) written[tgt][k] = 1;
    end
  endtask
endclass
