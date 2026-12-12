`timescale 1ns/1ps
`include "waycache_defs.vh"

// 双通道隔离并跑验证激励：通道甲与通道乙访问同组号不同数据时互不污染
module tb_dual_isolation;
    // 期望灯态随编译期规则：0 = 粘住至清除，1 = 只闪当拍
    localparam EXP_STICKY = (`WC_LAMP_PULSE_DEFAULT == 1'b0);
    reg clk;
    reg rst_n;

    reg a_req_valid, b_req_valid;
    wire a_req_ready, b_req_ready;
    reg [1:0] a_req_op, b_req_op;
    reg [13:0] a_req_addr, b_req_addr;
    reg [31:0] a_req_wdata, b_req_wdata;
    reg [3:0]  a_req_wstrb, b_req_wstrb;
    wire a_rsp_valid, b_rsp_valid;
    wire [31:0] a_rsp_rdata, b_rsp_rdata;
    wire a_rsp_hit, b_rsp_hit, a_rsp_err, b_rsp_err;

    wire a_mem_req_valid, a_mem_req_write, b_mem_req_valid, b_mem_req_write;
    wire [13:0] a_mem_req_addr, b_mem_req_addr;
    wire [31:0] a_mem_req_wdata, b_mem_req_wdata;
    reg a_mem_req_ready, a_mem_rsp_valid, b_mem_req_ready, b_mem_rsp_valid;
    reg [31:0] a_mem_rsp_rdata, b_mem_rsp_rdata;
    wire [15:0] a_cnt_miss, a_cnt_wb, b_cnt_miss, b_cnt_wb;
    reg  a_err_clear, b_err_clear;
    wire a_err_lamp, b_err_lamp;
    wire [15:0] a_err_rsp_count, b_err_rsp_count;

    reg [31:0] mem_a [0:1023];
    reg [31:0] mem_b [0:1023];
    // 通道乙慢存一度注入总线错误应答，用以证明甲侧守望灯不受牵连
    reg        b_mem_err_inject;
    reg [13:0] b_err_addr;
    reg        b_mem_rsp_err_q;
    reg        b_rsp_err_lat;
    reg        b_lamp_on_beat;
    // 在慢存报错应答当拍取样告警灯：以总线错误脉冲拍为准（与守望单元采样口径一致）
    always @(posedge clk) begin
        if (rst_n && dut.u_bank_beta.bus_err_pulse) b_lamp_on_beat <= b_err_lamp;
    end

    // 双线程并发取样：甲乙各由一个独立取样线程维护自己的私有灯态读数，
    // 两线程逐拍并行采样，任何一侧的读数都不得混入对方通道的报错事件。
    reg        a_priv_lamp, b_priv_lamp;
    reg [15:0] a_priv_cnt, b_priv_cnt;
    integer    a_priv_ticks, b_priv_ticks;
    integer    a_priv_lit_ticks, b_priv_lit_ticks;
    reg        a_priv_saw_lit, b_priv_saw_lit;
    reg        b_priv_cnt_monotonic_ok;
    reg [15:0] b_priv_cnt_prev;

    initial begin : lamp_private_samplers
        a_priv_lamp       = 1'b0;
        b_priv_lamp       = 1'b0;
        a_priv_cnt        = 16'd0;
        b_priv_cnt        = 16'd0;
        a_priv_ticks      = 0;
        b_priv_ticks      = 0;
        a_priv_lit_ticks  = 0;
        b_priv_lit_ticks  = 0;
        a_priv_saw_lit    = 1'b0;
        b_priv_saw_lit    = 1'b0;
        b_priv_cnt_prev   = 16'd0;
        b_priv_cnt_monotonic_ok = 1'b1;
        fork
            // 通道甲取样线程
            begin : thr_a
                forever begin
                    @(posedge clk);
                    if (rst_n) begin
                        a_priv_lamp  <= a_err_lamp;
                        a_priv_cnt   <= a_err_rsp_count;
                        a_priv_ticks <= a_priv_ticks + 1;
                        if (a_err_lamp === 1'b1) begin
                            a_priv_saw_lit   <= 1'b1;
                            a_priv_lit_ticks <= a_priv_lit_ticks + 1;
                        end
                    end
                end
            end
            // 通道乙取样线程
            begin : thr_b
                forever begin
                    @(posedge clk);
                    if (rst_n) begin
                        b_priv_lamp  <= b_err_lamp;
                        b_priv_cnt   <= b_err_rsp_count;
                        b_priv_ticks <= b_priv_ticks + 1;
                        if (b_err_lamp === 1'b1) begin
                            b_priv_saw_lit   <= 1'b1;
                            b_priv_lit_ticks <= b_priv_lit_ticks + 1;
                        end
                        // 私有计数只能单调递增，绝不可被对方通道事件改写
                        if (b_err_rsp_count < b_priv_cnt_prev) b_priv_cnt_monotonic_ok <= 1'b0;
                        b_priv_cnt_prev <= b_err_rsp_count;
                    end
                end
            end
        join
    end
    integer i;
    integer errors;

    dual_bank_guard dut (
        .clk             (clk),
        .rst_n           (rst_n),
        .a_req_valid     (a_req_valid),
        .a_req_ready     (a_req_ready),
        .a_req_op        (a_req_op),
        .a_req_addr      (a_req_addr),
        .a_req_wdata     (a_req_wdata),
        .a_req_wstrb     (a_req_wstrb),
        .a_rsp_valid     (a_rsp_valid),
        .a_rsp_rdata     (a_rsp_rdata),
        .a_rsp_hit       (a_rsp_hit),
        .a_rsp_err       (a_rsp_err),
        .a_err_clear     (a_err_clear),
        .a_err_lamp      (a_err_lamp),
        .a_err_rsp_count (a_err_rsp_count),
        .a_mem_req_valid (a_mem_req_valid),
        .a_mem_req_write (a_mem_req_write),
        .a_mem_req_addr  (a_mem_req_addr),
        .a_mem_req_wdata (a_mem_req_wdata),
        .a_mem_req_ready (a_mem_req_ready),
        .a_mem_rsp_valid (a_mem_rsp_valid),
        .a_mem_rsp_rdata (a_mem_rsp_rdata),
        .a_mem_rsp_err   (1'b0),
        .a_cnt_miss      (a_cnt_miss),
        .a_cnt_wb        (a_cnt_wb),
        .b_req_valid     (b_req_valid),
        .b_req_ready     (b_req_ready),
        .b_req_op        (b_req_op),
        .b_req_addr      (b_req_addr),
        .b_req_wdata     (b_req_wdata),
        .b_req_wstrb     (b_req_wstrb),
        .b_rsp_valid     (b_rsp_valid),
        .b_rsp_rdata     (b_rsp_rdata),
        .b_rsp_hit       (b_rsp_hit),
        .b_rsp_err       (b_rsp_err),
        .b_err_clear     (b_err_clear),
        .b_err_lamp      (b_err_lamp),
        .b_err_rsp_count (b_err_rsp_count),
        .b_mem_req_valid (b_mem_req_valid),
        .b_mem_req_write (b_mem_req_write),
        .b_mem_req_addr  (b_mem_req_addr),
        .b_mem_req_wdata (b_mem_req_wdata),
        .b_mem_req_ready (b_mem_req_ready),
        .b_mem_rsp_valid (b_mem_rsp_valid),
        .b_mem_rsp_rdata (b_mem_rsp_rdata),
        .b_mem_rsp_err   (b_mem_rsp_err_q),
        .b_cnt_miss      (b_cnt_miss),
        .b_cnt_wb        (b_cnt_wb)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // 独立 1 拍响应慢存甲与乙
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_mem_req_ready <= 1'b1;
            a_mem_rsp_valid <= 1'b0;
            a_mem_rsp_rdata <= 32'd0;
            b_mem_req_ready <= 1'b1;
            b_mem_rsp_valid <= 1'b0;
            b_mem_rsp_rdata <= 32'd0;
        end else begin
            a_mem_rsp_valid <= 1'b0;
            if (a_mem_req_valid && a_mem_req_ready) begin
                a_mem_rsp_valid <= 1'b1;
                if (a_mem_req_write) mem_a[a_mem_req_addr[9:0]] <= a_mem_req_wdata;
                else a_mem_rsp_rdata <= mem_a[a_mem_req_addr[9:0]];
            end
            b_mem_rsp_valid  <= 1'b0;
            b_mem_rsp_err_q  <= 1'b0;
            if (b_mem_req_valid && b_mem_req_ready) begin
                b_mem_rsp_valid <= 1'b1;
                if (b_mem_err_inject && (b_mem_req_addr == b_err_addr)) begin
                    // 乙侧错误应答：不得污染甲侧灯态与计数
                    b_mem_rsp_err_q <= 1'b1;
                end else if (b_mem_req_write) begin
                    mem_b[b_mem_req_addr[9:0]] <= b_mem_req_wdata;
                end else begin
                    b_mem_rsp_rdata <= mem_b[b_mem_req_addr[9:0]];
                end
            end
        end
    end

    task automatic run_a(input [1:0] op, input [13:0] addr, input [31:0] wdata);
        begin
            @(negedge clk); while (!a_req_ready) @(negedge clk);
            a_req_valid = 1'b1; a_req_op = op; a_req_addr = addr; a_req_wdata = wdata; a_req_wstrb = 4'b1111;
            @(negedge clk); a_req_valid = 1'b0;
            while (!a_rsp_valid) @(posedge clk);
            $display("BANK_A op=%0d addr=0x%04x hit=%0d rdata=0x%08x", op, addr, a_rsp_hit, a_rsp_rdata);
        end
    endtask

    task automatic run_b(input [1:0] op, input [13:0] addr, input [31:0] wdata);
        begin
            @(negedge clk); while (!b_req_ready) @(negedge clk);
            b_req_valid = 1'b1; b_req_op = op; b_req_addr = addr; b_req_wdata = wdata; b_req_wstrb = 4'b1111;
            @(negedge clk); b_req_valid = 1'b0;
            while (!b_rsp_valid) @(posedge clk);
            b_rsp_err_lat  = b_rsp_err;
            @(negedge clk);
            $display("BANK_B op=%0d addr=0x%04x hit=%0d err=%0d rdata=0x%08x lamp=%0d cnt=%0d",
                     op, addr, b_rsp_hit, b_rsp_err_lat, b_rsp_rdata, b_err_lamp, b_err_rsp_count);
        end
    endtask

    initial begin
        errors = 0;
        a_req_valid = 1'b0; b_req_valid = 1'b0;
        a_req_op = 2'd0; b_req_op = 2'd0;
        a_req_addr = 14'd0; b_req_addr = 14'd0;
        a_req_wdata = 32'd0; b_req_wdata = 32'd0;
        a_req_wstrb = 4'b1111; b_req_wstrb = 4'b1111;
        a_err_clear = 1'b0; b_err_clear = 1'b0;
        b_mem_err_inject = 1'b0; b_err_addr = 14'h0000;
        for (i = 0; i < 1024; i = i + 1) begin
            mem_a[i] = 32'hAA00_0000 | i;
            mem_b[i] = 32'hBB00_0000 | i;
        end

        rst_n = 1'b0;
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // 甲乙同时访问相同字地址 0x0010（组 4），写入截然不同的数据
        run_a(`WC_OP_WRITE, 14'h0010, 32'hA1A1_0010);
        run_b(`WC_OP_WRITE, 14'h0010, 32'hB2B2_0010);

        // 甲触发组 4 三路冲突替换写回，不应影响乙的命中与数据
        run_a(`WC_OP_WRITE, 14'h0050, 32'hA1A1_0050);
        run_a(`WC_OP_WRITE, 14'h0090, 32'hA1A1_0090);

        run_b(`WC_OP_READ,  14'h0010, 32'd0);
        if (!b_rsp_hit || b_rsp_rdata !== 32'hB2B2_0010 || b_cnt_wb !== 16'd0) errors = errors + 1;

        run_a(`WC_OP_READ,  14'h0010, 32'd0);
        if (a_rsp_rdata !== 32'hA1A1_0010 || a_cnt_wb < 16'd1) errors = errors + 1;

        // 报错灯私有读数：仅向通道乙注入错误应答，乙灯当拍亮，甲灯始终不亮
        b_lamp_on_beat = 1'b0;
        b_mem_err_inject = 1'b1; b_err_addr = 14'h0014;
        run_b(`WC_OP_READ, 14'h0014, 32'd0);
        @(negedge clk);
        if (!b_rsp_err_lat || !b_lamp_on_beat || b_err_rsp_count !== 16'd1) begin
            $display("FAIL_B_LAMP rsp_err=%0d lamp_on_beat=%0d cnt=%0d", b_rsp_err_lat, b_lamp_on_beat, b_err_rsp_count);
            errors = errors + 1;
        end
        if (a_err_lamp || a_err_rsp_count !== 16'd0) begin
            $display("FAIL_A_LEAKED lamp=%0d cnt=%0d", a_err_lamp, a_err_rsp_count);
            errors = errors + 1;
        end
        b_mem_err_inject = 1'b0;
        // 乙侧灯态跨拍形态：粘住规则下保持至显式清除，只闪规则下立即熄灭；甲侧始终不受牵连
        repeat (4) @(negedge clk);
        if (b_err_lamp !== EXP_STICKY || a_err_lamp) begin
            $display("FAIL_B_HOLD lamp_b=%0d exp_b=%0d lamp_a=%0d", b_err_lamp, EXP_STICKY, a_err_lamp);
            errors = errors + 1;
        end
        @(negedge clk); b_err_clear = 1'b1;
        @(negedge clk); b_err_clear = 1'b0;
        @(negedge clk);
        if (b_err_lamp || a_err_lamp) begin
            $display("FAIL_CLEAR_ISO lamp_b=%0d lamp_a=%0d", b_err_lamp, a_err_lamp);
            errors = errors + 1;
        end
        // 双线程并发取样核对：乙线程看到过私有灯亮，甲线程从未看到灯亮；
        // 两线程均持续取样且乙线程计数单调，证明读数互不串扰
        if (!b_priv_saw_lit || a_priv_saw_lit || a_priv_cnt !== 16'd0
            || b_priv_cnt !== 16'd1 || !b_priv_cnt_monotonic_ok) begin
            $display("FAIL_CONCURRENT a_lit=%0d b_lit=%0d a_cnt=%0d b_cnt=%0d mono=%0d",
                     a_priv_saw_lit, b_priv_saw_lit, a_priv_cnt, b_priv_cnt, b_priv_cnt_monotonic_ok);
            errors = errors + 1;
        end
        $display("LAMP_ISOLATION a_lamp_final=%0d a_err_cnt=%0d b_lamp_final=%0d b_err_cnt=%0d a_priv_lamp=%0d a_priv_cnt=%0d b_priv_lamp=%0d b_priv_cnt=%0d a_ticks=%0d b_ticks=%0d a_lit_ticks=%0d b_lit_ticks=%0d concurrent=1",
                 a_err_lamp, a_err_rsp_count, b_err_lamp, b_err_rsp_count,
                 a_priv_lamp, a_priv_cnt, b_priv_lamp, b_priv_cnt,
                 a_priv_ticks, b_priv_ticks, a_priv_lit_ticks, b_priv_lit_ticks);

        $display("SUMMARY a_miss=%0d a_wb=%0d b_miss=%0d b_wb=%0d errors=%0d",
                 a_cnt_miss, a_cnt_wb, b_cnt_miss, b_cnt_wb, errors);
        if (errors == 0) begin
            $display("SIM_PASS dual_isolation");
        end else begin
            $display("SIM_FAIL dual_isolation errors=%0d", errors);
            $fatal(1);
        end
        $finish;
    end
endmodule
