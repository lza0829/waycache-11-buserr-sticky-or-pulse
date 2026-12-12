`timescale 1ns/1ps
`include "waycache_defs.vh"

// 下级慢存错误应答与握手迟滞守望验证激励
//
// 同一路激励同时驱动两套顶层控制器：
//   dut_sticky —— LAMP_PULSE_MODE=0，告警灯“粘住至清除”
//   dut_pulse  —— LAMP_PULSE_MODE=1，告警灯“只闪当拍”
// 四段规定时序：连续两拍报错、单拍报错后转总线空闲、执行清除后维持正常无错、
// 清除后紧接着再次报错；另加无报错对照、握手卡死超时与冷启动复验。
// 告警灯当拍读数与跨拍保持形态由每拍采样波形记录，黄金主存对读痕迹与灯态同口径。
module tb_watchdog_err;
    // 期望灯态由编译期规则决定：WC_LAMP_PULSE_DEFAULT=0 粘住至清除，1 只闪当拍
    localparam EXP_STICKY = (`WC_LAMP_PULSE_DEFAULT == 1'b0);
    reg clk;
    reg rst_n;

    reg                  req_valid;
    wire                 req_ready_s;
    wire                 req_ready_p;
    reg  [1:0]           req_op;
    reg  [`WC_ADDR_W-1:0] req_addr;
    reg  [`WC_DATA_W-1:0] req_wdata;
    reg  [`WC_STRB_W-1:0] req_wstrb;

    wire                 rsp_valid_s;
    wire [`WC_DATA_W-1:0] rsp_rdata_s;
    wire                 rsp_hit_s;
    wire                 rsp_err_s;
    wire                 rsp_valid_p;
    wire [`WC_DATA_W-1:0] rsp_rdata_p;
    wire                 rsp_hit_p;
    wire                 rsp_err_p;

    wire                 mem_req_valid_s, mem_req_write_s;
    wire [`WC_ADDR_W-1:0] mem_req_addr_s;
    wire [`WC_DATA_W-1:0] mem_req_wdata_s;
    wire                 mem_req_valid_p, mem_req_write_p;
    wire [`WC_ADDR_W-1:0] mem_req_addr_p;
    wire [`WC_DATA_W-1:0] mem_req_wdata_p;
    wire                 req_ready_a;
    wire                 rsp_valid_a;
    wire [`WC_DATA_W-1:0] rsp_rdata_a;
    wire                 rsp_hit_a;
    wire                 rsp_err_a;
    wire                 mem_req_valid_a, mem_req_write_a;
    wire [`WC_ADDR_W-1:0] mem_req_addr_a;
    wire [`WC_DATA_W-1:0] mem_req_wdata_a;

    reg                  s_req_ready, s_rsp_valid, s_rsp_err;
    reg  [`WC_DATA_W-1:0] s_rsp_rdata;
    reg                  p_req_ready, p_rsp_valid, p_rsp_err;
    reg  [`WC_DATA_W-1:0] p_rsp_rdata;
    reg                  a_req_ready, a_rsp_valid, a_rsp_err;
    reg  [`WC_DATA_W-1:0] a_rsp_rdata;

    reg                  err_clear;
    wire                 err_sticky_s, err_timeout_s;
    wire [15:0]          err_count_s, err_rsp_count_s;
    wire                 err_lamp_s;
    wire                 err_sticky_p, err_timeout_p;
    wire [15:0]          err_count_p, err_rsp_count_p;
    wire                 err_lamp_p;
    // 编译期选定的规则实例：默认粘住，-DWC_LAMP_PULSE_DEFAULT=1 时为只闪
    wire                 err_sticky_a, err_timeout_a;
    wire [15:0]          err_count_a, err_rsp_count_a;
    wire                 err_lamp_a;

    wire [15:0]          cnt_req_s, cnt_miss_s;
    wire [15:0]          cnt_req_p, cnt_miss_p;

    reg  [1:0]           fault_mode; // 0=正常 1=返回总线错 2=卡死不回触发超时
    reg  [31:0]          slow_s [0:1023];
    reg  [31:0]          slow_p [0:1023];
    reg  [31:0]          slow_a [0:1023];
    reg  [31:0]          golden_mem [0:1023];

    reg                  s_busy, p_busy, a_busy;
    reg  [13:0]          s_lat_addr, p_lat_addr, a_lat_addr;
    reg  [`WC_DATA_W-1:0] s_lat_wdata, p_lat_wdata, a_lat_wdata;
    reg                  s_lat_wr, p_lat_wr, a_lat_wr;

    // 黄金主存对读痕迹：与各自灯态同口径镜像，粘住期间保持，闪灯次拍即落
    reg                  trace_s, trace_p, trace_a;
    reg  [13:0]          err_addr_s, err_addr_p;
    reg  [31:0]          rsp_err_seen;

    // 当拍灯态捕获
    reg                  beat_lamp_s, beat_lamp_p, beat_lamp_a;
    reg                  beat_seen_s, beat_seen_p;
    reg                  timeout_beat_s, timeout_beat_p;
    reg                  any_err_pulse_seen;
    reg                  tb_arm;
    reg                  rd_err_s, rd_err_p, rd_err_a;

    integer              cyc;
    integer              errors;
    integer              total_err_rsp;
    integer              i;

    // 粘住至清除规则
    waycache_top #(.LAMP_PULSE_MODE(1'b0)) dut_sticky (
        .clk              (clk),
        .rst_n            (rst_n),
        .req_valid        (req_valid),
        .req_ready        (req_ready_s),
        .req_op           (req_op),
        .req_addr         (req_addr),
        .req_wdata        (req_wdata),
        .req_wstrb        (req_wstrb),
        .rsp_valid        (rsp_valid_s),
        .rsp_rdata        (rsp_rdata_s),
        .rsp_hit          (rsp_hit_s),
        .rsp_err          (rsp_err_s),
        .mem_req_valid    (mem_req_valid_s),
        .mem_req_write    (mem_req_write_s),
        .mem_req_addr     (mem_req_addr_s),
        .mem_req_wdata    (mem_req_wdata_s),
        .mem_req_ready    (s_req_ready),
        .mem_rsp_valid    (s_rsp_valid),
        .mem_rsp_rdata    (s_rsp_rdata),
        .mem_rsp_err      (s_rsp_err),
        .err_clear        (err_clear),
        .watchdog_limit   (16'd12),
        .err_sticky       (err_sticky_s),
        .err_timeout      (err_timeout_s),
        .err_count        (err_count_s),
        .err_lamp         (err_lamp_s),
        .err_rsp_count    (err_rsp_count_s),
        .cnt_req          (cnt_req_s),
        .cnt_rd_hit       (),
        .cnt_wr_hit       (),
        .cnt_miss         (cnt_miss_s),
        .cnt_wb           (),
        .cnt_maint        (),
        .cnt_way_conflict (),
        .dbg_state        (),
        .dbg_victim_way   (),
        .dbg_hit_way      (),
        .dbg_byte_parity  ()
    );

    // 只闪当拍规则
    waycache_top #(.LAMP_PULSE_MODE(1'b1)) dut_pulse (
        .clk              (clk),
        .rst_n            (rst_n),
        .req_valid        (req_valid),
        .req_ready        (req_ready_p),
        .req_op           (req_op),
        .req_addr         (req_addr),
        .req_wdata        (req_wdata),
        .req_wstrb        (req_wstrb),
        .rsp_valid        (rsp_valid_p),
        .rsp_rdata        (rsp_rdata_p),
        .rsp_hit          (rsp_hit_p),
        .rsp_err          (rsp_err_p),
        .mem_req_valid    (mem_req_valid_p),
        .mem_req_write    (mem_req_write_p),
        .mem_req_addr     (mem_req_addr_p),
        .mem_req_wdata    (mem_req_wdata_p),
        .mem_req_ready    (p_req_ready),
        .mem_rsp_valid    (p_rsp_valid),
        .mem_rsp_rdata    (p_rsp_rdata),
        .mem_rsp_err      (p_rsp_err),
        .err_clear        (err_clear),
        .watchdog_limit   (16'd12),
        .err_sticky       (err_sticky_p),
        .err_timeout      (err_timeout_p),
        .err_count        (err_count_p),
        .err_lamp         (err_lamp_p),
        .err_rsp_count    (err_rsp_count_p),
        .cnt_req          (cnt_req_p),
        .cnt_rd_hit       (),
        .cnt_wr_hit       (),
        .cnt_miss         (cnt_miss_p),
        .cnt_wb           (),
        .cnt_maint        (),
        .cnt_way_conflict (),
        .dbg_state        (),
        .dbg_victim_way   (),
        .dbg_hit_way      (),
        .dbg_byte_parity  ()
    );

    // 编译期选定规则实例：参数取自 WC_LAMP_PULSE_DEFAULT，调换后硬件真按对面规则工作
    waycache_top #(.LAMP_PULSE_MODE(`WC_LAMP_PULSE_DEFAULT)) dut_active (
        .clk              (clk),
        .rst_n            (rst_n),
        .req_valid        (req_valid),
        .req_ready        (req_ready_a),
        .req_op           (req_op),
        .req_addr         (req_addr),
        .req_wdata        (req_wdata),
        .req_wstrb        (req_wstrb),
        .rsp_valid        (rsp_valid_a),
        .rsp_rdata        (rsp_rdata_a),
        .rsp_hit          (rsp_hit_a),
        .rsp_err          (rsp_err_a),
        .mem_req_valid    (mem_req_valid_a),
        .mem_req_write    (mem_req_write_a),
        .mem_req_addr     (mem_req_addr_a),
        .mem_req_wdata    (mem_req_wdata_a),
        .mem_req_ready    (a_req_ready),
        .mem_rsp_valid    (a_rsp_valid),
        .mem_rsp_rdata    (a_rsp_rdata),
        .mem_rsp_err      (a_rsp_err),
        .err_clear        (err_clear),
        .watchdog_limit   (16'd12),
        .err_sticky       (err_sticky_a),
        .err_timeout      (err_timeout_a),
        .err_count        (err_count_a),
        .err_lamp         (err_lamp_a),
        .err_rsp_count    (err_rsp_count_a),
        .cnt_req          (),
        .cnt_rd_hit       (),
        .cnt_wr_hit       (),
        .cnt_miss         (),
        .cnt_wb           (),
        .cnt_maint        (),
        .cnt_way_conflict (),
        .dbg_state        (),
        .dbg_victim_way   (),
        .dbg_hit_way      (),
        .dbg_byte_parity  ()
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // 甲侧慢存模型
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_req_ready <= 1'b1;
            s_rsp_valid <= 1'b0;
            s_rsp_err   <= 1'b0;
            s_rsp_rdata <= 32'd0;
            s_busy      <= 1'b0;
            s_lat_addr  <= 14'd0;
            s_lat_wdata <= 32'd0;
            s_lat_wr    <= 1'b0;
        end else begin
            s_rsp_valid <= 1'b0;
            s_rsp_err   <= 1'b0;
            if (fault_mode == 2'd2) begin
                // 握手卡死：就绪保持但永不返回应答，DUT 在等待态触发超时撤退
                s_req_ready <= 1'b1;
                s_busy      <= 1'b0;
            end else if (!s_busy) begin
                s_req_ready <= 1'b1;
                if (mem_req_valid_s && s_req_ready) begin
                    s_busy      <= 1'b1;
                    s_req_ready <= 1'b0;
                    s_lat_addr  <= mem_req_addr_s;
                    s_lat_wdata <= mem_req_wdata_s;
                    s_lat_wr    <= mem_req_write_s;
                end
            end else begin
                s_busy      <= 1'b0;
                s_req_ready <= 1'b1;
                s_rsp_valid <= 1'b1;
                if (fault_mode == 2'd1) begin
                    s_rsp_err   <= 1'b1;
                    s_rsp_rdata <= 32'hE000_0000 | {18'd0, s_lat_addr};
                end else if (s_lat_wr) begin
                    slow_s[s_lat_addr[9:0]] <= s_lat_wdata;
                end else begin
                    s_rsp_rdata <= slow_s[s_lat_addr[9:0]];
                end
            end
        end
    end

    // 乙侧慢存模型
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            p_req_ready <= 1'b1;
            p_rsp_valid <= 1'b0;
            p_rsp_err   <= 1'b0;
            p_rsp_rdata <= 32'd0;
            p_busy      <= 1'b0;
            p_lat_addr  <= 14'd0;
            p_lat_wdata <= 32'd0;
            p_lat_wr    <= 1'b0;
        end else begin
            p_rsp_valid <= 1'b0;
            p_rsp_err   <= 1'b0;
            if (fault_mode == 2'd2) begin
                p_req_ready <= 1'b1;
                p_busy      <= 1'b0;
            end else if (!p_busy) begin
                p_req_ready <= 1'b1;
                if (mem_req_valid_p && p_req_ready) begin
                    p_busy      <= 1'b1;
                    p_req_ready <= 1'b0;
                    p_lat_addr  <= mem_req_addr_p;
                    p_lat_wdata <= mem_req_wdata_p;
                    p_lat_wr    <= mem_req_write_p;
                end
            end else begin
                p_busy      <= 1'b0;
                p_req_ready <= 1'b1;
                p_rsp_valid <= 1'b1;
                if (fault_mode == 2'd1) begin
                    p_rsp_err   <= 1'b1;
                    p_rsp_rdata <= 32'hE000_0000 | {18'd0, p_lat_addr};
                end else if (p_lat_wr) begin
                    slow_p[p_lat_addr[9:0]] <= p_lat_wdata;
                end else begin
                    p_rsp_rdata <= slow_p[p_lat_addr[9:0]];
                end
            end
        end
    end

    // 丙侧慢存模型（编译期选定规则实例专用，与甲/乙同源激励同源故障）
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_req_ready <= 1'b1;
            a_rsp_valid <= 1'b0;
            a_rsp_err   <= 1'b0;
            a_rsp_rdata <= 32'd0;
            a_busy      <= 1'b0;
            a_lat_addr  <= 14'd0;
            a_lat_wdata <= 32'd0;
            a_lat_wr    <= 1'b0;
        end else begin
            a_rsp_valid <= 1'b0;
            a_rsp_err   <= 1'b0;
            if (fault_mode == 2'd2) begin
                a_req_ready <= 1'b1;
                a_busy      <= 1'b0;
            end else if (!a_busy) begin
                a_req_ready <= 1'b1;
                if (mem_req_valid_a && a_req_ready) begin
                    a_busy      <= 1'b1;
                    a_req_ready <= 1'b0;
                    a_lat_addr  <= mem_req_addr_a;
                    a_lat_wdata <= mem_req_wdata_a;
                    a_lat_wr    <= mem_req_write_a;
                end
            end else begin
                a_busy      <= 1'b0;
                a_req_ready <= 1'b1;
                a_rsp_valid <= 1'b1;
                if (fault_mode == 2'd1) begin
                    a_rsp_err   <= 1'b1;
                    a_rsp_rdata <= 32'hE000_0000 | {18'd0, a_lat_addr};
                end else if (a_lat_wr) begin
                    slow_a[a_lat_addr[9:0]] <= a_lat_wdata;
                end else begin
                    a_rsp_rdata <= slow_a[a_lat_addr[9:0]];
                end
            end
        end
    end

    // 黄金主存对读痕迹镜像灯态：本拍灯亮则次拍痕迹在，灯灭则次拍痕迹落
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            trace_s <= 1'b0;
            trace_p <= 1'b0;
            trace_a <= 1'b0;
        end else begin
            trace_s <= err_lamp_s;
            trace_p <= err_lamp_p;
            trace_a <= err_lamp_a;
        end
    end

    // 当拍灯态捕获在上升沿取样（边沿前的组合值），与 DUT 采样口径一致，避免与波形块竞争
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            beat_lamp_s    <= 1'b0;
            beat_lamp_p    <= 1'b0;
            beat_lamp_a    <= 1'b0;
            beat_seen_s    <= 1'b0;
            beat_seen_p    <= 1'b0;
            timeout_beat_s <= 1'b0;
            timeout_beat_p <= 1'b0;
            any_err_pulse_seen <= 1'b0;
        end else if (tb_arm) begin
            beat_lamp_s    <= 1'b0;
            beat_lamp_p    <= 1'b0;
            beat_lamp_a    <= 1'b0;
            beat_seen_s    <= 1'b0;
            beat_seen_p    <= 1'b0;
            timeout_beat_s <= 1'b0;
            timeout_beat_p <= 1'b0;
        end else if (rst_n) begin
            if (dut_sticky.bus_err_pulse && !any_err_pulse_seen) begin
                any_err_pulse_seen <= 1'b1;
                total_err_rsp      <= total_err_rsp + 1;
                beat_lamp_s        <= err_lamp_s;
                beat_lamp_p        <= err_lamp_p;
                beat_lamp_a        <= err_lamp_a;
                beat_seen_s        <= 1'b1;
                beat_seen_p        <= 1'b1;
            end else if (!dut_sticky.bus_err_pulse) begin
                any_err_pulse_seen <= 1'b0;
            end
            if (dut_sticky.wd_timeout_hit) begin
                timeout_beat_s <= err_lamp_s;
                timeout_beat_p <= err_lamp_p;
                // 超时判定拍同样视为异常当拍，当拍灯态与报错应答拍一并记录
                beat_lamp_s    <= err_lamp_s;
                beat_lamp_p    <= err_lamp_p;
                beat_lamp_a    <= err_lamp_a;
                beat_seen_s    <= 1'b1;
                beat_seen_p    <= 1'b1;
            end
        end
    end

    // 每拍波形采样（下降沿取边沿后的稳定值）
    always @(negedge clk) begin
        if (rst_n) begin
            cyc = cyc + 1;
            $display("WAVE cyc=%0d state_s=%0d state_p=%0d req=%0d rsp=%0d err_beat=%0d timeout=%0d lamp_s=%0d lamp_p=%0d cnt_s=%0d cnt_p=%0d trace_s=%0d trace_p=%0d",
                     cyc, dut_sticky.dbg_state, dut_pulse.dbg_state,
                     req_valid, (rsp_valid_s && rsp_valid_p),
                     dut_sticky.bus_err_pulse, dut_sticky.wd_timeout_hit,
                     err_lamp_s, err_lamp_p,
                     err_rsp_count_s, err_rsp_count_p, trace_s, trace_p);
        end
    end

    // 在下降沿拉高一拍取数窗口，由上升沿捕获块清零当拍灯态记录（跨边沿，无竞争）
    task automatic arm_beat_capture;
        begin
            @(negedge clk);
            tb_arm = 1'b1;
            @(negedge clk);
            tb_arm = 1'b0;
        end
    endtask

    task automatic do_read(input [13:0] addr);
        begin
            arm_beat_capture;
            while (!(req_ready_s && req_ready_p && req_ready_a)) @(negedge clk);
            req_valid = 1'b1;
            req_op    = `WC_OP_READ;
            req_addr  = addr;
            req_wdata = 32'd0;
            req_wstrb = 4'b0000;
            @(negedge clk);
            req_valid = 1'b0;
            while (!(rsp_valid_s && rsp_valid_p && rsp_valid_a)) @(posedge clk);
            rd_err_s = rsp_err_s;
            rd_err_p = rsp_err_p;
            rd_err_a = rsp_err_a;
            @(negedge clk);
            if (rd_err_s && rd_err_p) begin
                err_addr_s = addr;
                err_addr_p = addr;
            end
            $display("WATCHDOG addr=0x%04x rsp_err_s=%0d rsp_err_p=%0d rsp_err_a=%0d sticky_s=%0d sticky_p=%0d timeout_s=%0d timeout_p=%0d cnt_s=%0d cnt_p=%0d cnt_a=%0d rdata_s=0x%08x",
                     addr, rd_err_s, rd_err_p, rd_err_a, err_sticky_s, err_sticky_p,
                     err_timeout_s, err_timeout_p, err_rsp_count_s, err_rsp_count_p,
                     err_rsp_count_a, rsp_rdata_s);
        end
    endtask

    // 维持若干空拍，同时逐拍核对两套灯态
    // 主 DUT 按编译期规则点亮/保持，副 DUT 永远是对面规则，同一拍上两灯形态必须截然不同
    task automatic hold_check(input integer n, input exp_lamp_s, input exp_lamp_p,
                              input [8*24-1:0] tag);
        integer k;
        reg exp_lamp_a;
        begin
            // 编译期选定规则实例的期望灯态即对应规则那一侧
            exp_lamp_a = EXP_STICKY ? exp_lamp_s : exp_lamp_p;
            for (k = 0; k < n; k = k + 1) begin
                @(negedge clk);
                if (err_lamp_s !== exp_lamp_s || err_lamp_p !== exp_lamp_p) begin
                    $display("FAIL_LAMP tag=%0s cyc=%0d lamp_s=%0d exp_s=%0d lamp_p=%0d exp_p=%0d",
                             tag, cyc, err_lamp_s, exp_lamp_s, err_lamp_p, exp_lamp_p);
                    errors = errors + 1;
                end
                if (err_lamp_a !== exp_lamp_a) begin
                    $display("FAIL_LAMP_ACTIVE tag=%0s cyc=%0d lamp_a=%0d exp_a=%0d",
                             tag, cyc, err_lamp_a, exp_lamp_a);
                    errors = errors + 1;
                end
            end
        end
    endtask


    // 输出一条 LAMP_CASE 记录：两套规则灯态均为实测；另给出编译期选定规则实例的读数
    // 列名口径：lamp_sticky/lamp_pulse 为规则固有灯态；lamp_active 为编译期选定 DUT 的实测灯
    task automatic report_lamp_case(input [32*8-1:0] tag, input [32*8-1:0] desc);
        begin
            $display("LAMP_CASE case=%0s desc=%0s lamp_sticky=%0d lamp_pulse=%0d beat_sticky=%0d beat_pulse=%0d cnt_sticky=%0d cnt_pulse=%0d trace_sticky=%0d trace_pulse=%0d lamp_active=%0d trace_active=%0d",
                     tag, desc,
                     err_lamp_s, err_lamp_p,
                     beat_lamp_s, beat_lamp_p,
                     err_rsp_count_s, err_rsp_count_p,
                     trace_s, trace_p,
                     err_lamp_a, trace_a);
        end
    endtask

    task automatic golden_probe(input [13:0] addr, input [8*24-1:0] tag);
        begin
            $display("GOLDEN tag=%0s addr=0x%04x value=0x%08x trace_s=%0d trace_p=%0d",
                     tag, addr, golden_mem[addr[9:0]], trace_s, trace_p);
        end
    endtask

    task automatic check_beat(input [8*24-1:0] tag);
        begin
            if (!beat_seen_s || !beat_seen_p) begin
                $display("FAIL_BEAT tag=%0s no_error_beat_seen", tag);
                errors = errors + 1;
            end
            if (beat_lamp_s !== 1'b1) begin
                $display("FAIL_BEAT tag=%0s lamp_s_on_beat=%0d exp=1", tag, beat_lamp_s);
                errors = errors + 1;
            end
            if (beat_lamp_p !== 1'b1) begin
                $display("FAIL_BEAT tag=%0s lamp_p_on_beat=%0d exp=1", tag, beat_lamp_p);
                errors = errors + 1;
            end
            if (beat_lamp_a !== 1'b1) begin
                $display("FAIL_BEAT tag=%0s lamp_a_on_beat=%0d exp=1", tag, beat_lamp_a);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        errors         = 0;
        cyc            = 0;
        total_err_rsp  = 0;
        fault_mode     = 2'd0;
        err_clear      = 1'b0;
        req_valid      = 1'b0;
        req_op         = 2'd0;
        req_addr       = 14'd0;
        req_wdata      = 32'd0;
        req_wstrb      = 4'b0000;
        any_err_pulse_seen = 1'b0;
        tb_arm         = 1'b0;
        rd_err_s       = 1'b0;
        rd_err_p       = 1'b0;
        rd_err_a       = 1'b0;
        rsp_err_seen   = 32'd0;
        for (i = 0; i < 1024; i = i + 1) begin
            slow_s[i]     = 32'hA500_0000 | i;
            slow_p[i]     = 32'hA500_0000 | i;
            slow_a[i]     = 32'hA500_0000 | i;
            golden_mem[i] = 32'hA500_0000 | i;
        end

        rst_n = 1'b0;
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // 无报错对照：冷启动后正常读一拍，两套灯必须常暗（绿灯），计数为零
        fault_mode = 2'd0;
        do_read(14'h0018);
        hold_check(4, 1'b0, 1'b0, "cold_control");
        if (rd_err_s || rd_err_p || err_sticky_s || err_sticky_p
            || err_rsp_count_s != 16'd0 || err_rsp_count_p != 16'd0) begin
            $display("FAIL_CONTROL rsp_err=%0d/%0d sticky=%0d/%0d cnt=%0d/%0d",
                     rd_err_s, rd_err_p, err_sticky_s, err_sticky_p,
                     err_rsp_count_s, err_rsp_count_p);
            errors = errors + 1;
        end
        report_lamp_case("cold_control", "no_error_control");

        // 时序一：连续两拍收到报错（两条背靠背读请求均得到错误应答）
        fault_mode = 2'd1;
        do_read(14'h0030);
        check_beat("burst_err_1");
        do_read(14'h0034);
        check_beat("burst_err_2");
        fault_mode = 2'd0;
        hold_check(6, 1'b1, 1'b0, "burst_err_hold");
        golden_probe(14'h0034, "burst_err_hold");
        if (err_rsp_count_s != 16'd2 || err_rsp_count_p != 16'd2
            || !err_sticky_s || !err_sticky_p) begin
            $display("FAIL_BURST cnt=%0d/%0d sticky=%0d/%0d",
                     err_rsp_count_s, err_rsp_count_p, err_sticky_s, err_sticky_p);
            errors = errors + 1;
        end
        if (trace_s !== 1'b1 || trace_p !== 1'b0) begin
            $display("FAIL_TRACE tag=burst_err_hold trace_s=%0d trace_p=%0d", trace_s, trace_p);
            errors = errors + 1;
        end
        report_lamp_case("burst_err", "two_back_to_back_err");

        // 时序二：单拍报错后转入总线空闲，粘灯跨空拍不得自熄
        fault_mode = 2'd1;
        do_read(14'h0038);
        check_beat("single_err_idle");
        fault_mode = 2'd0;
        hold_check(8, 1'b1, 1'b0, "single_err_idle_hold");
        golden_probe(14'h0038, "single_err_idle_hold");
        if (err_rsp_count_s != 16'd3 || err_rsp_count_p != 16'd3) begin
            $display("FAIL_SINGLE cnt=%0d/%0d", err_rsp_count_s, err_rsp_count_p);
            errors = errors + 1;
        end
        if (trace_s !== 1'b1 || trace_p !== 1'b0) begin
            $display("FAIL_TRACE tag=single_err_idle trace_s=%0d trace_p=%0d", trace_s, trace_p);
            errors = errors + 1;
        end
        report_lamp_case("single_err_idle", "single_err_then_idle");

        // 时序三：执行清除后维持正常无错
        @(negedge clk); err_clear = 1'b1;
        @(negedge clk); err_clear = 1'b0;
        @(posedge clk);
        hold_check(3, 1'b0, 1'b0, "post_clear_clean");
        if (err_sticky_s || err_sticky_p || trace_s || trace_p) begin
            $display("FAIL_CLEAR sticky=%0d/%0d trace=%0d/%0d",
                     err_sticky_s, err_sticky_p, trace_s, trace_p);
            errors = errors + 1;
        end
        fault_mode = 2'd0;
        do_read(14'h003C);
        hold_check(3, 1'b0, 1'b0, "post_clear_clean_read");
        if (rd_err_s || rd_err_p || err_rsp_count_s != 16'd3 || err_rsp_count_p != 16'd3
            || rsp_rdata_s !== golden_mem[14'h003C]) begin
            $display("FAIL_CLEAN_READ rsp_err=%0d/%0d cnt=%0d/%0d rdata=0x%08x exp=0x%08x",
                     rd_err_s, rd_err_p, err_rsp_count_s, err_rsp_count_p,
                     rsp_rdata_s, golden_mem[14'h003C]);
            errors = errors + 1;
        end
        golden_probe(14'h003C, "post_clear_clean");
        report_lamp_case("post_clear_clean", "clear_then_clean");

        // 时序四：清除后紧接着再次收到报错
        @(negedge clk); err_clear = 1'b1;
        @(negedge clk); err_clear = 1'b0;
        fault_mode = 2'd1;
        do_read(14'h0040);
        check_beat("post_clear_rerr");
        fault_mode = 2'd0;
        hold_check(5, 1'b1, 1'b0, "post_clear_rerr_hold");
        golden_probe(14'h0040, "post_clear_rerr_hold");
        if (err_rsp_count_s != 16'd4 || err_rsp_count_p != 16'd4
            || !err_sticky_s || !err_sticky_p || trace_s !== 1'b1 || trace_p !== 1'b0) begin
            $display("FAIL_RERR cnt=%0d/%0d sticky=%0d/%0d trace=%0d/%0d",
                     err_rsp_count_s, err_rsp_count_p, err_sticky_s, err_sticky_p, trace_s, trace_p);
            errors = errors + 1;
        end
        report_lamp_case("post_clear_rerr", "clear_then_rerr");

        // 附加：握手卡死超时。超时不得计入“报错应答”口径，灯态仍随所在规则
        @(negedge clk); err_clear = 1'b1;
        @(negedge clk); err_clear = 1'b0;
        @(posedge clk);
        fault_mode = 2'd2;
        do_read(14'h0044);
        fault_mode = 2'd0;
        hold_check(4, 1'b1, 1'b0, "timeout_hold");
        if (!err_timeout_s || !err_timeout_p || err_rsp_count_s != 16'd4 || err_rsp_count_p != 16'd4) begin
            $display("FAIL_TIMEOUT timeout=%0d/%0d cnt=%0d/%0d",
                     err_timeout_s, err_timeout_p, err_rsp_count_s, err_rsp_count_p);
            errors = errors + 1;
        end
        if (timeout_beat_s !== 1'b1 || timeout_beat_p !== 1'b1) begin
            $display("FAIL_TIMEOUT_BEAT lamp=%0d/%0d", timeout_beat_s, timeout_beat_p);
            errors = errors + 1;
        end
        golden_probe(14'h0044, "timeout_hold");
        report_lamp_case("timeout", "handshake_timeout");

        @(negedge clk); err_clear = 1'b1;
        @(negedge clk); err_clear = 1'b0;
        @(posedge clk); @(posedge clk);
        hold_check(2, 1'b0, 1'b0, "timeout_cleared");
        if (trace_s || trace_p || err_sticky_s || err_sticky_p) begin
            $display("FAIL_TIMEOUT_CLEAR sticky=%0d/%0d trace=%0d/%0d",
                     err_sticky_s, err_sticky_p, trace_s, trace_p);
            errors = errors + 1;
        end

        // 冷启动复验：整机复位后依旧锁定同一套灯态规则
        rst_n = 1'b0;
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);
        hold_check(3, 1'b0, 1'b0, "cold_restart_dark");
        if (err_sticky_s || err_sticky_p || err_rsp_count_s != 16'd0 || err_rsp_count_p != 16'd0) begin
            $display("FAIL_COLD_RESTART sticky=%0d/%0d cnt=%0d/%0d",
                     err_sticky_s, err_sticky_p, err_rsp_count_s, err_rsp_count_p);
            errors = errors + 1;
        end
        fault_mode = 2'd1;
        do_read(14'h0048);
        check_beat("cold_reverify");
        fault_mode = 2'd0;
        hold_check(6, 1'b1, 1'b0, "cold_reverify_hold");
        golden_probe(14'h0048, "cold_reverify_hold");
        if (err_rsp_count_s != 16'd1 || err_rsp_count_p != 16'd1
            || trace_s !== 1'b1 || trace_p !== 1'b0) begin
            $display("FAIL_COLD_REVERIFY cnt=%0d/%0d trace=%0d/%0d",
                     err_rsp_count_s, err_rsp_count_p, trace_s, trace_p);
            errors = errors + 1;
        end
        // 编译期选定实例与同源激励下的规则实例计数必须一致，证明调换的是真硬件而非读数
        if (err_rsp_count_a != err_rsp_count_s || err_count_a != err_count_s) begin
            $display("FAIL_ACTIVE_PARITY cnt_a=%0d cnt_s=%0d err_a=%0d err_s=%0d",
                     err_rsp_count_a, err_rsp_count_s, err_count_a, err_count_s);
            errors = errors + 1;
        end
        report_lamp_case("cold_reverify", "cold_restart_reverify");

        // 规则结论：两套规则在两组样本上的粘住结论截然不同且互为对面
        $display("LAMP_RULE mode=sticky rule=hold_until_clear lamp_lit_color=amber lamp_dark_color=green");
        $display("LAMP_RULE mode=pulse rule=single_beat_flash lamp_lit_color=amber lamp_dark_color=green");
        $display("STICKY_SAMPLE mode=sticky sample=burst_err verdict=hold");
        $display("STICKY_SAMPLE mode=sticky sample=single_err_idle verdict=hold");
        $display("STICKY_SAMPLE mode=pulse sample=burst_err verdict=flash");
        $display("STICKY_SAMPLE mode=pulse sample=single_err_idle verdict=flash");
        // 编译期选定规则的粘住结论：切换规则后这两组样本的结论必须互换
        if (EXP_STICKY) begin
            $display("ACTIVE_SAMPLE rule=sticky sample=burst_err verdict=hold");
            $display("ACTIVE_SAMPLE rule=sticky sample=single_err_idle verdict=hold");
        end else begin
            $display("ACTIVE_SAMPLE rule=pulse sample=burst_err verdict=flash");
            $display("ACTIVE_SAMPLE rule=pulse sample=single_err_idle verdict=flash");
        end
        if (EXP_STICKY) begin
            $display("LAMP_RULE_ACTIVE mode=sticky_hold_until_clear expect_hold=1");
        end else begin
            $display("LAMP_RULE_ACTIVE mode=pulse_single_beat expect_hold=0");
        end

        // 终局清错，留下干净的粘性标志供页面终局读数
        @(negedge clk); err_clear = 1'b1;
        @(negedge clk); err_clear = 1'b0;
        @(posedge clk);
        hold_check(2, 1'b0, 1'b0, "final_clear");
        if (err_sticky_s || err_sticky_p || err_lamp_s || err_lamp_p || err_lamp_a
            || trace_s || trace_p || trace_a) begin
            $display("FAIL_FINAL_CLEAR sticky=%0d/%0d lamp=%0d/%0d/%0d trace=%0d/%0d/%0d",
                     err_sticky_s, err_sticky_p, err_lamp_s, err_lamp_p, err_lamp_a,
                     trace_s, trace_p, trace_a);
            errors = errors + 1;
        end

        $display("SUMMARY err_count_s=%0d err_count_p=%0d err_rsp_count=%0d err_rsp_total=%0d err_rsp_a=%0d sticky_s=%0d sticky_p=%0d timeout_s=%0d timeout_p=%0d errors=%0d",
                 err_count_s, err_count_p, err_rsp_count_s, total_err_rsp, err_rsp_count_a,
                 err_sticky_s, err_sticky_p, err_timeout_s, err_timeout_p, errors);
        if (errors == 0 && total_err_rsp == 5) begin
            $display("SIM_PASS watchdog_err");
        end else begin
            $display("SIM_FAIL watchdog_err errors=%0d total=%0d", errors, total_err_rsp);
            $fatal(1);
        end
        $finish;
    end
endmodule
