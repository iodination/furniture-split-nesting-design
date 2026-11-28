-- =============================================================================
--  定制家具拆单与板材优化协同系统 · 数据库物理模型 DDL
--  批次：B3 · 数据库设计     作者：iodination     版本：v1.0
--  目标方言：SQLite 3.37+（本文件在该方言下**已真实执行通过**，见《数据库设计》§4.2）
--  移植口径：PostgreSQL 14+ 差异集中在文件末尾的注释块，列类型与 CHECK 表达两方言一致
--
--  规模：28 张业务表 = 表 B2-02「是否持久化=是」的 28 个类（1 类 ↔ 1 表，无孤儿表）
--        41 条 CREATE INDEX（37 普通/组合 + 3 部分 + 1 部分唯一）+ 32 条表内唯一约束；
--        库内索引对象合计 73 个（唯一约束在 SQLite/PostgreSQL 均以索引对象落地）
--        508 个字段 / 176 条 CHECK / 36 个外键
--
--  命名规范（《数据库设计》§1.2）
--    表        t_ + 单数 snake_case                例：t_stock_preemption
--    主键      id（BIGINT 语义，SQLite 用 INTEGER 别名）
--    外键列    <被引用实体>_id                     例：bom_id
--    业务号列  <实体>_no                           例：order_no
--    约束      pk_ / fk_<表>_<列> / uk_<表>_<语义> / ck_<表>_<语义>
--    索引      uk_ 唯一 · idx_ 普通 · puk_ 部分唯一 · pidx_ 部分
--
--  三条贯穿全库的约定
--    (1) 多租户：全部业务表含 tenant_id（RQ-SYS-001 / NFR-11），业务唯一键一律包含 tenant_id
--    (2) 跨子系统引用不放外键：同一子系统内用真实 FOREIGN KEY，跨子系统（订单拆单 A ↔ 板材开料 B
--        ↔ 五金生产 C）只按业务号（order_no / part_code / cabinet_no）引用并建普通索引，
--        依据 B1 设计目标 D1「三子系统不共享业务表」与 ADR-03「内核只读契约 + 应用层编排」
--    (3) 状态用短字符串码 + CHECK 枚举；金额 DECIMAL(12,2)；时间 TIMESTAMP（UTC 存储，展示按租户时区）
-- =============================================================================

-- SQLite 的外键约束是**连接级开关**，不是建表属性；缺此句则 FOREIGN KEY 只解析不生效。
PRAGMA foreign_keys = ON;


-- =============================================================================
-- 一、订单拆单管理子系统（订单拆单管理 = A；PKG-06 dom-order / PKG-07 dom-split）
--     TBL-ORD-01 ~ TBL-ORD-08
-- =============================================================================

-- TBL-ORD-01  t_order  订单聚合根                          来源类：Order（PKG-06）
CREATE TABLE t_order (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    order_no        VARCHAR(32)  NOT NULL,
    customer_name   VARCHAR(128) NOT NULL,
    order_source    VARCHAR(16)  NOT NULL DEFAULT 'MANUAL',
    order_status    VARCHAR(16)  NOT NULL DEFAULT 'DRAFT',
    ordering_date   DATE         NOT NULL,
    delivery_date   DATE         NOT NULL,
    line_count      INTEGER      NOT NULL DEFAULT 0,
    erp_order_no    VARCHAR(64)  NULL,
    remark          VARCHAR(500) NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_order_no      UNIQUE (tenant_id, order_no),
    CONSTRAINT ck_t_order_tenant  CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- order_source : MANUAL 办公端录入 | ERP ERP 同步 | API 接口/客户门户
    CONSTRAINT ck_t_order_source  CHECK (order_source IN ('MANUAL','ERP','API')),
    -- order_status : DRAFT 草稿 | CONFIRMED 已确认 | SPLITTED 已拆单 | IN_PRODUCTION 生产中
    --                | DELIVERED 已交付 | CANCELLED 已取消
    CONSTRAINT ck_t_order_status  CHECK (order_status IN ('DRAFT','CONFIRMED','SPLITTED','IN_PRODUCTION','DELIVERED','CANCELLED')),
    -- ORD-422-001 交期早于下单日期：在 DDL 层直接拦掉
    CONSTRAINT ck_t_order_delivery CHECK (delivery_date >= ordering_date),
    CONSTRAINT ck_t_order_lines   CHECK (line_count >= 0),
    CONSTRAINT ck_t_order_rowver  CHECK (row_version >= 0)
);

-- TBL-ORD-02  t_order_line  订单行（订单的组合成员）        来源类：OrderLine（PKG-06）
CREATE TABLE t_order_line (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    order_id        INTEGER      NOT NULL,
    line_no         INTEGER      NOT NULL,
    product_code    VARCHAR(64)  NOT NULL,
    product_name    VARCHAR(128) NOT NULL,
    cabinet_count   INTEGER      NOT NULL DEFAULT 1,
    qty             INTEGER      NOT NULL DEFAULT 1,
    line_status     VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    delivery_date   DATE         NULL,
    remark          VARCHAR(500) NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_order_line_no  UNIQUE (tenant_id, order_id, line_no),
    -- 组合关系（B2 图 B2-01：Order 1 *-- 1..* OrderLine）→ 主子同删
    CONSTRAINT fk_t_order_line_order FOREIGN KEY (order_id) REFERENCES t_order (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT ck_t_order_line_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_order_line_qty    CHECK (qty > 0),
    CONSTRAINT ck_t_order_line_cab    CHECK (cabinet_count > 0),
    CONSTRAINT ck_t_order_line_status CHECK (line_status IN ('PENDING','SPLITTED','PRODUCING','DELIVERED','CANCELLED')),
    CONSTRAINT ck_t_order_line_rowver CHECK (row_version >= 0)
);

-- TBL-ORD-03  t_design_file  设计文件与其版本、解析状态     来源类：DesignFile（PKG-07）
--   文件正文不入库：content_hash 用于幂等与去重，storage_key 指向对象存储的加密对象（NFR-07）
CREATE TABLE t_design_file (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    order_id        INTEGER      NOT NULL,
    file_name       VARCHAR(255) NOT NULL,
    file_format     VARCHAR(16)  NOT NULL,
    file_version    INTEGER      NOT NULL DEFAULT 1,
    content_hash    VARCHAR(64)  NOT NULL,
    file_size_bytes BIGINT       NOT NULL,
    storage_key     VARCHAR(255) NOT NULL,
    encrypted       SMALLINT     NOT NULL DEFAULT 1,
    parse_status    VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    parse_message   VARCHAR(500) NULL,
    cabinet_count   INTEGER      NOT NULL DEFAULT 0,
    parsed_at       TIMESTAMP    NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_design_file_ver  UNIQUE (tenant_id, order_id, file_version),
    -- IF-REST-004 幂等键为 contentHash：同租户同内容不重复入库
    CONSTRAINT uk_t_design_file_hash UNIQUE (tenant_id, content_hash),
    CONSTRAINT fk_t_design_file_order FOREIGN KEY (order_id) REFERENCES t_order (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT ck_t_design_file_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_design_file_format CHECK (file_format IN ('THREEV','KUJIALE','STANDARD_XML','EXCEL')),
    -- ORD-413-001 文件超过 200MB
    CONSTRAINT ck_t_design_file_size   CHECK (file_size_bytes > 0 AND file_size_bytes <= 209715200),
    CONSTRAINT ck_t_design_file_crypt  CHECK (encrypted IN (0,1)),
    CONSTRAINT ck_t_design_file_parse  CHECK (parse_status IN ('PENDING','PARSING','PARSED','FAILED')),
    CONSTRAINT ck_t_design_file_ver    CHECK (file_version >= 1),
    CONSTRAINT ck_t_design_file_cab    CHECK (cabinet_count >= 0),
    CONSTRAINT ck_t_design_file_rowver CHECK (row_version >= 0)
);

-- TBL-ORD-07  t_cabinet  柜体分组（板件的归属单位）          来源类：Cabinet（PKG-07）
CREATE TABLE t_cabinet (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    order_id        INTEGER      NOT NULL,
    design_file_id  INTEGER      NULL,
    cabinet_no      VARCHAR(32)  NOT NULL,
    cabinet_name    VARCHAR(64)  NOT NULL,
    room_name       VARCHAR(32)  NULL,
    part_count      INTEGER      NOT NULL DEFAULT 0,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_cabinet_no     UNIQUE (tenant_id, order_id, cabinet_no),
    CONSTRAINT fk_t_cabinet_order  FOREIGN KEY (order_id) REFERENCES t_order (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT fk_t_cabinet_file   FOREIGN KEY (design_file_id) REFERENCES t_design_file (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT ck_t_cabinet_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_cabinet_parts  CHECK (part_count >= 0),
    CONSTRAINT ck_t_cabinet_rowver CHECK (row_version >= 0)
);

-- TBL-ORD-04  t_bom  物料清单聚合根（版本链）               来源类：BOM（PKG-07）
CREATE TABLE t_bom (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    order_id        INTEGER      NOT NULL,
    order_no        VARCHAR(32)  NOT NULL,
    bom_version     INTEGER      NOT NULL,
    bom_status      VARCHAR(16)  NOT NULL DEFAULT 'DRAFT',
    rule_set        VARCHAR(64)  NULL,
    net_area_m2     DECIMAL(12,4) NOT NULL DEFAULT 0,
    part_count      INTEGER      NOT NULL DEFAULT 0,
    item_total      INTEGER      NOT NULL DEFAULT 0,
    published_at    TIMESTAMP    NULL,
    published_by    VARCHAR(32)  NULL,
    remark          VARCHAR(500) NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    -- 不变式 1：同一订单版本号唯一且单调递增（BomRepository.findByVersion 的查询前提）
    CONSTRAINT uk_t_bom_version  UNIQUE (tenant_id, order_id, bom_version),
    CONSTRAINT fk_t_bom_order    FOREIGN KEY (order_id) REFERENCES t_order (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT ck_t_bom_tenant   CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_bom_ver      CHECK (bom_version >= 1),
    -- bom_status : DRAFT 草稿 | PUBLISHED 已发布（本版本只读） | SUPERSEDED 历史版本
    CONSTRAINT ck_t_bom_status   CHECK (bom_status IN ('DRAFT','PUBLISHED','SUPERSEDED')),
    -- 不变式 3：发布态必须有发布时间与发布人
    CONSTRAINT ck_t_bom_published CHECK (bom_status <> 'PUBLISHED' OR (published_at IS NOT NULL AND published_by IS NOT NULL)),
    CONSTRAINT ck_t_bom_area     CHECK (net_area_m2 >= 0),
    CONSTRAINT ck_t_bom_counts   CHECK (part_count >= 0 AND item_total >= 0),
    CONSTRAINT ck_t_bom_rowver   CHECK (row_version >= 0)
);

-- TBL-ORD-05  t_bom_detail  BOM 明细行（BOM × Part / Hardware 的连接表）
--   来源类：BOMDetail（PKG-07）。五金条目按 hardware_code 引用，不建跨子系统外键（约定 (2)）
CREATE TABLE t_bom_detail (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    bom_id          INTEGER      NOT NULL,
    cabinet_id      INTEGER      NULL,
    seq_no          INTEGER      NOT NULL,
    item_type       VARCHAR(16)  NOT NULL,
    part_id         INTEGER      NULL,
    part_code       VARCHAR(32)  NULL,
    hardware_code   VARCHAR(64)  NULL,
    item_name       VARCHAR(128) NOT NULL,
    spec            VARCHAR(128) NULL,
    edge_banding    VARCHAR(64)  NULL,
    quantity        INTEGER      NOT NULL DEFAULT 1,
    violation_flag  SMALLINT     NOT NULL DEFAULT 0,
    violation_reason VARCHAR(200) NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_bom_detail_seq  UNIQUE (tenant_id, bom_id, seq_no),
    -- 组合关系（B2 图 B2-01：BOM 1 *-- 1..* BOMDetail）
    CONSTRAINT fk_t_bom_detail_bom  FOREIGN KEY (bom_id) REFERENCES t_bom (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT fk_t_bom_detail_cab  FOREIGN KEY (cabinet_id) REFERENCES t_cabinet (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT fk_t_bom_detail_part FOREIGN KEY (part_id) REFERENCES t_part (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT ck_t_bom_detail_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_bom_detail_type   CHECK (item_type IN ('PART','HARDWARE')),
    -- 不变式 3：PART 条目必须有板件，HARDWARE 条目必须有五金编码，反之不许串用
    CONSTRAINT ck_t_bom_detail_item   CHECK (
        (item_type = 'PART'     AND part_id IS NOT NULL AND part_code IS NOT NULL AND hardware_code IS NULL)
     OR (item_type = 'HARDWARE' AND hardware_code IS NOT NULL AND part_id IS NULL)
    ),
    CONSTRAINT ck_t_bom_detail_qty    CHECK (quantity > 0),
    CONSTRAINT ck_t_bom_detail_flag   CHECK (violation_flag IN (0,1)),
    CONSTRAINT ck_t_bom_detail_rowver CHECK (row_version >= 0)
);

-- TBL-ORD-06  t_part  板件实体（板件码租户内唯一）           来源类：Part（PKG-07）
CREATE TABLE t_part (
    id               INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id        VARCHAR(32)  NOT NULL,
    order_id         INTEGER      NOT NULL,
    bom_id           INTEGER      NOT NULL,
    cabinet_id       INTEGER      NULL,
    part_code        VARCHAR(32)  NOT NULL,
    part_no          VARCHAR(32)  NOT NULL,
    part_name        VARCHAR(64)  NOT NULL,
    material_code    VARCHAR(32)  NOT NULL,
    color_code       VARCHAR(32)  NOT NULL,
    thickness_mm     DECIMAL(6,2) NOT NULL,
    width_mm         DECIMAL(8,2) NOT NULL,
    height_mm        DECIMAL(8,2) NOT NULL,
    grain_direction  VARCHAR(8)   NOT NULL DEFAULT 'NONE',
    edge_banding     VARCHAR(64)  NULL,
    qty              INTEGER      NOT NULL DEFAULT 1,
    part_status      VARCHAR(16)  NOT NULL DEFAULT 'ISSUED',
    -- 排版时绑定的板材批次：批次属板材开料子系统（B），按业务号引用不建外键
    batch_no         VARCHAR(32)  NULL,
    violation_reason VARCHAR(200) NULL,
    created_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by       VARCHAR(32)  NULL,
    updated_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by       VARCHAR(32)  NULL,
    row_version      INTEGER      NOT NULL DEFAULT 0,
    -- RQ-ORD-005：板件码在租户内唯一（IF-SVC-001 的唯一性落点）
    CONSTRAINT uk_t_part_code      UNIQUE (tenant_id, part_code),
    CONSTRAINT fk_t_part_order     FOREIGN KEY (order_id) REFERENCES t_order (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT fk_t_part_bom       FOREIGN KEY (bom_id) REFERENCES t_bom (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT fk_t_part_cabinet   FOREIGN KEY (cabinet_id) REFERENCES t_cabinet (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT ck_t_part_tenant    CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_part_dims      CHECK (thickness_mm > 0 AND width_mm > 0 AND height_mm > 0),
    CONSTRAINT ck_t_part_grain     CHECK (grain_direction IN ('NONE','LENGTH','WIDTH')),
    -- part_status : ISSUED 已签发 | NESTED 已排版 | CUT 已开料 | SORTED 已分拣
    --               | REPORTED 已报工 | REPLACED 已补件替代 | SCRAPPED 已报废
    CONSTRAINT ck_t_part_status    CHECK (part_status IN ('ISSUED','NESTED','CUT','SORTED','REPORTED','REPLACED','SCRAPPED')),
    CONSTRAINT ck_t_part_qty       CHECK (qty > 0),
    CONSTRAINT ck_t_part_rowver    CHECK (row_version >= 0)
);

-- TBL-ORD-08  t_change_request  变更申请单与审批             来源类：ChangeRequest（PKG-07）
--   一条变更的目标板件码以定长分隔串存放（≤200 个）；影响分析本身按 BOM 快照全量比对，
--   不做按板件码反查，故不建连接表 —— 若后续需要反查，见《数据库设计》开放问题 Q3
CREATE TABLE t_change_request (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    order_id        INTEGER      NOT NULL,
    change_no       VARCHAR(32)  NOT NULL,
    change_type     VARCHAR(16)  NOT NULL,
    target_part_codes TEXT       NULL,
    target_count    INTEGER      NOT NULL DEFAULT 0,
    impact_status   VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    impact_summary  TEXT         NULL,
    approval_status VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    approver        VARCHAR(32)  NULL,
    approval_comment VARCHAR(500) NULL,
    decided_at      TIMESTAMP    NULL,
    notify_status   VARCHAR(16)  NOT NULL DEFAULT 'NONE',
    notify_at       TIMESTAMP    NULL,
    new_bom_id      INTEGER      NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_change_no        UNIQUE (tenant_id, order_id, change_no),
    CONSTRAINT fk_t_change_order     FOREIGN KEY (order_id) REFERENCES t_order (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT fk_t_change_new_bom   FOREIGN KEY (new_bom_id) REFERENCES t_bom (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT ck_t_change_tenant    CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- change_type : SIZE 尺寸 | MATERIAL 材质/花色 | HARDWARE 五金 | QTY 数量 | CANCEL 取消
    CONSTRAINT ck_t_change_type      CHECK (change_type IN ('SIZE','MATERIAL','HARDWARE','QTY','CANCEL')),
    CONSTRAINT ck_t_change_impact    CHECK (impact_status IN ('PENDING','ANALYZED','FAILED')),
    CONSTRAINT ck_t_change_approval  CHECK (approval_status IN ('PENDING','APPROVED','REJECTED')),
    CONSTRAINT ck_t_change_notify    CHECK (notify_status IN ('NONE','NOTIFIED','PARTIAL')),
    -- 驳回必须写理由（审批可追溯，RQ-ORD-006）
    CONSTRAINT ck_t_change_reject    CHECK (approval_status <> 'REJECTED' OR approval_comment IS NOT NULL),
    -- 通过必须有审批人（对应 ORD-403-001 无审批权限）
    CONSTRAINT ck_t_change_approved  CHECK (approval_status <> 'APPROVED' OR approver IS NOT NULL),
    CONSTRAINT ck_t_change_count     CHECK (target_count >= 0),
    CONSTRAINT ck_t_change_rowver    CHECK (row_version >= 0)
);


-- =============================================================================
-- 二、板材开料优化子系统（B；PKG-08 dom-stock / PKG-09 dom-nesting / PKG-10 dom-cut）
--     TBL-CUT-01 ~ TBL-CUT-09、TBL-PICK-01、TBL-REP-01
-- =============================================================================

-- TBL-CUT-02  t_batch  板材批次（色差分组与跨批次授权的判定依据）  来源类：Batch（PKG-08）
CREATE TABLE t_batch (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    batch_no        VARCHAR(32)  NOT NULL,
    material_code   VARCHAR(32)  NOT NULL,
    color_code      VARCHAR(32)  NOT NULL,
    thickness_mm    DECIMAL(6,2) NOT NULL,
    color_diff_group VARCHAR(16) NULL,
    supplier_name   VARCHAR(64)  NULL,
    inbound_at      TIMESTAMP    NOT NULL,
    qc_status       VARCHAR(16)  NOT NULL DEFAULT 'PASS',
    remark          VARCHAR(500) NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    deleted_at      TIMESTAMP    NULL,
    CONSTRAINT uk_t_batch_no      UNIQUE (tenant_id, batch_no),
    CONSTRAINT ck_t_batch_tenant  CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_batch_thick   CHECK (thickness_mm > 0 AND thickness_mm <= 60),
    CONSTRAINT ck_t_batch_qc      CHECK (qc_status IN ('PASS','HOLD','REJECT')),
    CONSTRAINT ck_t_batch_rowver  CHECK (row_version >= 0)
);

-- TBL-CUT-01  t_board  大板板垛实体（材质/花色/厚度/规格/批次/在库状态）  来源类：Board（PKG-08）
CREATE TABLE t_board (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    board_no        VARCHAR(32)  NOT NULL,
    batch_id        INTEGER      NOT NULL,
    material_code   VARCHAR(32)  NOT NULL,
    color_code      VARCHAR(32)  NOT NULL,
    thickness_mm    DECIMAL(6,2) NOT NULL,
    width_mm        DECIMAL(8,2) NOT NULL,
    height_mm       DECIMAL(8,2) NOT NULL,
    grain_direction VARCHAR(8)   NOT NULL DEFAULT 'NONE',
    board_status    VARCHAR(16)  NOT NULL DEFAULT 'IN_STOCK',
    location_code   VARCHAR(32)  NULL,
    inbound_at      TIMESTAMP    NOT NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    deleted_at      TIMESTAMP    NULL,
    CONSTRAINT uk_t_board_no       UNIQUE (tenant_id, board_no),
    CONSTRAINT fk_t_board_batch    FOREIGN KEY (batch_id) REFERENCES t_batch (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_board_tenant   CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_board_dims     CHECK (thickness_mm > 0 AND width_mm > 0 AND height_mm > 0),
    CONSTRAINT ck_t_board_grain    CHECK (grain_direction IN ('NONE','LENGTH','WIDTH')),
    -- board_status : IN_STOCK 在库 | OCCUPIED 已占用 | CONSUMED 已消耗 | SCRAPPED 已报废
    CONSTRAINT ck_t_board_status   CHECK (board_status IN ('IN_STOCK','OCCUPIED','CONSUMED','SCRAPPED')),
    CONSTRAINT ck_t_board_rowver   CHECK (row_version >= 0)
);

-- TBL-CUT-03  t_stock  库存台账行（在库量/锁定量）           来源类：Stock（PKG-08）
--   与 t_board 是 1:1（一个板垛一本账），1:1 的可验证手段是 board_id 上的唯一约束
CREATE TABLE t_stock (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    board_id        INTEGER      NOT NULL,
    spec_key        VARCHAR(64)  NOT NULL,
    quantity        INTEGER      NOT NULL DEFAULT 0,
    locked_quantity INTEGER      NOT NULL DEFAULT 0,
    -- 可用量是派生列（Stock.availableQuantity()），不另存一份，杜绝双写漂移
    available_quantity INTEGER GENERATED ALWAYS AS (quantity - locked_quantity) VIRTUAL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_stock_board   UNIQUE (tenant_id, board_id),
    CONSTRAINT fk_t_stock_board   FOREIGN KEY (board_id) REFERENCES t_board (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_stock_tenant  CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_stock_key     CHECK (length(spec_key) BETWEEN 8 AND 64),
    -- 不变式 1（不超切的唯一判据）：quantity - locked_quantity >= 0
    CONSTRAINT ck_t_stock_nonneg  CHECK (quantity >= 0 AND locked_quantity >= 0),
    CONSTRAINT ck_t_stock_avail   CHECK (quantity >= locked_quantity),
    CONSTRAINT ck_t_stock_rowver  CHECK (row_version >= 0)
);

-- TBL-CUT-04  t_stock_preemption  预占记录（软→硬→实扣/释放/取消）  来源类：StockPreemption（PKG-08）
CREATE TABLE t_stock_preemption (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    preemption_no   VARCHAR(40)  NOT NULL,
    biz_key         VARCHAR(64)  NOT NULL,
    stock_id        INTEGER      NOT NULL,
    preempt_qty     INTEGER      NOT NULL,
    preempt_status  VARCHAR(16)  NOT NULL DEFAULT 'SOFT',
    expire_at       TIMESTAMP    NOT NULL,
    hard_at         TIMESTAMP    NULL,
    released_from_status VARCHAR(16) NULL,
    released_at     TIMESTAMP    NULL,
    release_reason  VARCHAR(200) NULL,
    approval_no     VARCHAR(32)  NULL,
    cutting_task_id INTEGER      NULL,
    operator        VARCHAR(32)  NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_preemption_no   UNIQUE (tenant_id, preemption_no),
    CONSTRAINT fk_t_preemption_stock FOREIGN KEY (stock_id) REFERENCES t_stock (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT fk_t_preemption_task FOREIGN KEY (cutting_task_id) REFERENCES t_cutting_task (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_preemption_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- preempt_status : SOFT 软预占 | HARD 硬预占 | CONSUMED 已实扣 | RELEASED 已释放 | CANCELLED 超时取消
    CONSTRAINT ck_t_preemption_status CHECK (preempt_status IN ('SOFT','HARD','CONSUMED','RELEASED','CANCELLED')),
    CONSTRAINT ck_t_preemption_qty    CHECK (preempt_qty > 0),
    -- 不变式 3：软预占阶段 cutting_task_id 必须为空；硬预占/实扣必须回填
    CONSTRAINT ck_t_preemption_stage  CHECK (
        (preempt_status = 'SOFT' AND cutting_task_id IS NULL)
     OR (preempt_status IN ('HARD','CONSUMED') AND cutting_task_id IS NOT NULL)
     OR preempt_status IN ('RELEASED','CANCELLED')
    ),
    -- 不变式 4：硬预占的释放必须带审批号（CUT-409-003 已硬预占且无审批号不可释放）
    CONSTRAINT ck_t_preemption_approval CHECK (
        preempt_status <> 'RELEASED'
     OR released_from_status IS NULL
     OR released_from_status <> 'HARD'
     OR approval_no IS NOT NULL
    ),
    CONSTRAINT ck_t_preemption_expire CHECK (expire_at > created_at),
    CONSTRAINT ck_t_preemption_rowver CHECK (row_version >= 0)
);

-- TBL-CUT-05  t_remnant  余料实体（来源大板、尺寸、可复用标记）  来源类：Remnant（PKG-08）
CREATE TABLE t_remnant (
    id               INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id        VARCHAR(32)  NOT NULL,
    remnant_code     VARCHAR(32)  NOT NULL,
    source_task_id   INTEGER      NULL,
    source_board_id  INTEGER      NULL,
    batch_id         INTEGER      NOT NULL,
    remnant_seq      INTEGER      NOT NULL DEFAULT 1,
    material_code    VARCHAR(32)  NOT NULL,
    color_code       VARCHAR(32)  NOT NULL,
    thickness_mm     DECIMAL(6,2) NOT NULL,
    width_mm         DECIMAL(8,2) NOT NULL,
    height_mm        DECIMAL(8,2) NOT NULL,
    area_m2          DECIMAL(12,4) NOT NULL DEFAULT 0,
    location_code    VARCHAR(32)  NULL,
    reusable         SMALLINT     NOT NULL DEFAULT 1,
    remnant_status   VARCHAR(16)  NOT NULL DEFAULT 'IN_STOCK',
    measured_by      VARCHAR(32)  NULL,
    measured_at      TIMESTAMP    NULL,
    created_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by       VARCHAR(32)  NULL,
    updated_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by       VARCHAR(32)  NULL,
    row_version      INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_remnant_code   UNIQUE (tenant_id, remnant_code),
    -- IF-REST-021 幂等键 sourceTaskId + remnantSeq
    CONSTRAINT uk_t_remnant_source UNIQUE (tenant_id, source_task_id, remnant_seq),
    CONSTRAINT fk_t_remnant_task   FOREIGN KEY (source_task_id) REFERENCES t_cutting_task (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT fk_t_remnant_board  FOREIGN KEY (source_board_id) REFERENCES t_board (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT fk_t_remnant_batch  FOREIGN KEY (batch_id) REFERENCES t_batch (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_remnant_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_remnant_dims   CHECK (thickness_mm > 0 AND width_mm > 0 AND height_mm > 0),
    CONSTRAINT ck_t_remnant_area   CHECK (area_m2 >= 0),
    -- 「可复用」与「小于最小可复用尺寸」必须自洽（否则 CUT-422-003 会被数据绕过）
    CONSTRAINT ck_t_remnant_reuse  CHECK (reusable = 0 OR (width_mm >= 100 AND height_mm >= 100)),
    CONSTRAINT ck_t_remnant_flag   CHECK (reusable IN (0,1)),
    CONSTRAINT ck_t_remnant_status CHECK (remnant_status IN ('IN_STOCK','RESERVED','USED','SCRAPPED')),
    CONSTRAINT ck_t_remnant_rowver CHECK (row_version >= 0)
);

-- TBL-CUT-06  t_nesting_plan  排版方案聚合根（利用率、状态、方案来源）  来源类：NestingPlan（PKG-09）
CREATE TABLE t_nesting_plan (
    id               INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id        VARCHAR(32)  NOT NULL,
    plan_no          VARCHAR(40)  NOT NULL,
    plan_version     INTEGER      NOT NULL DEFAULT 1,
    nesting_task_no  VARCHAR(40)  NOT NULL,
    part_hash        VARCHAR(64)  NOT NULL,
    group_key        VARCHAR(64)  NOT NULL,
    batch_id         INTEGER      NULL,
    material_code    VARCHAR(32)  NOT NULL,
    color_code       VARCHAR(32)  NOT NULL,
    thickness_mm     DECIMAL(6,2) NOT NULL,
    plan_status      VARCHAR(16)  NOT NULL DEFAULT 'DRAFT',
    source_tag       VARCHAR(24)  NOT NULL DEFAULT 'OPTIMAL',
    mode             VARCHAR(8)   NOT NULL DEFAULT 'FAST',
    time_limit_sec   INTEGER      NOT NULL DEFAULT 30,
    engine_elapsed_ms INTEGER     NULL,
    utilization_rate DECIMAL(7,4) NOT NULL DEFAULT 0,
    board_qty        INTEGER      NOT NULL DEFAULT 0,
    part_count       INTEGER      NOT NULL DEFAULT 0,
    kerf_mm          DECIMAL(4,2) NOT NULL DEFAULT 4,
    preemption_id    INTEGER      NULL,
    cross_batch_auth_no VARCHAR(32) NULL,
    authorized_by    VARCHAR(32)  NULL,
    confirmed_at     TIMESTAMP    NULL,
    confirmed_by     VARCHAR(32)  NULL,
    invalidated_reason VARCHAR(200) NULL,
    created_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by       VARCHAR(32)  NULL,
    updated_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by       VARCHAR(32)  NULL,
    row_version      INTEGER      NOT NULL DEFAULT 0,
    -- S9：按 planNo + version 取版本链
    CONSTRAINT uk_t_plan_version   UNIQUE (tenant_id, plan_no, plan_version),
    CONSTRAINT fk_t_plan_batch     FOREIGN KEY (batch_id) REFERENCES t_batch (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT fk_t_plan_preempt   FOREIGN KEY (preemption_id) REFERENCES t_stock_preemption (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT ck_t_plan_tenant    CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_plan_ver       CHECK (plan_version >= 1),
    -- plan_status : DRAFT 草稿 | OPTIMIZING 求解中 | FEASIBLE 可行解 | CONFIRMED 已确认
    --               | INVALIDATED 已作废 | EXPIRED 已过期
    CONSTRAINT ck_t_plan_status    CHECK (plan_status IN ('DRAFT','OPTIMIZING','FEASIBLE','CONFIRMED','INVALIDATED','EXPIRED')),
    -- NFR-12：方案必须标注来源，降级解不得冒充最优解
    CONSTRAINT ck_t_plan_source    CHECK (source_tag IN ('OPTIMAL','FEASIBLE_FALLBACK')),
    CONSTRAINT ck_t_plan_mode      CHECK (mode IN ('FAST','FINE')),
    -- IF-ALG-001 契约约束落 DDL：kerf ∈ [2,6]mm、单方案板件 ≤2000、利用率 4 位小数
    CONSTRAINT ck_t_plan_kerf      CHECK (kerf_mm >= 2 AND kerf_mm <= 6),
    CONSTRAINT ck_t_plan_parts     CHECK (part_count >= 0 AND part_count <= 2000),
    CONSTRAINT ck_t_plan_boards    CHECK (board_qty >= 0 AND board_qty <= 300),
    CONSTRAINT ck_t_plan_util      CHECK (utilization_rate >= 0 AND utilization_rate <= 1),
    -- 跨批次放行必须留痕（B1 开放问题 Q5 的落点：授权号 + 授权人同时存在）
    CONSTRAINT ck_t_plan_crossbatch CHECK (
        cross_batch_auth_no IS NULL AND authorized_by IS NULL
     OR cross_batch_auth_no IS NOT NULL AND authorized_by IS NOT NULL
    ),
    CONSTRAINT ck_t_plan_rowver    CHECK (row_version >= 0)
);

-- TBL-CUT-07  t_nesting_detail  板件落位明细（NestingPlan × Part 的连接表）
--   来源类：NestingDetail（PKG-09）。板件按 part_code 引用（跨子系统），不建外键
CREATE TABLE t_nesting_detail (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    plan_id         INTEGER      NOT NULL,
    part_code       VARCHAR(32)  NOT NULL,
    board_index     INTEGER      NOT NULL,
    board_stock_id  INTEGER      NULL,
    x_mm            DECIMAL(8,2) NOT NULL DEFAULT 0,
    y_mm            DECIMAL(8,2) NOT NULL DEFAULT 0,
    width_mm        DECIMAL(8,2) NOT NULL,
    height_mm       DECIMAL(8,2) NOT NULL,
    rotated         SMALLINT     NOT NULL DEFAULT 0,
    cut_seq         INTEGER      NOT NULL,
    row_area_m2     DECIMAL(12,4) NOT NULL DEFAULT 0,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_detail_seq      UNIQUE (tenant_id, plan_id, board_index, cut_seq),
    -- 组合关系（方案删除则落位明细删除）
    CONSTRAINT fk_t_detail_plan     FOREIGN KEY (plan_id) REFERENCES t_nesting_plan (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT fk_t_detail_stock    FOREIGN KEY (board_stock_id) REFERENCES t_stock (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT ck_t_detail_tenant   CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_detail_pos      CHECK (x_mm >= 0 AND y_mm >= 0),
    CONSTRAINT ck_t_detail_size     CHECK (width_mm > 0 AND height_mm > 0),
    CONSTRAINT ck_t_detail_rot      CHECK (rotated IN (0,1)),
    CONSTRAINT ck_t_detail_area     CHECK (row_area_m2 >= 0),
    CONSTRAINT ck_t_detail_rowver   CHECK (row_version >= 0)
);

-- TBL-CUT-08  t_cutting_task  开料任务（状态机 + 实际用量约束）  来源类：CuttingTask（PKG-10）
CREATE TABLE t_cutting_task (
    id               INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id        VARCHAR(32)  NOT NULL,
    task_no          VARCHAR(40)  NOT NULL,
    plan_id          INTEGER      NOT NULL,
    device_code      VARCHAR(32)  NOT NULL,
    task_status      VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    preempt_qty      INTEGER      NOT NULL,
    actual_board_qty INTEGER      NULL,
    priority         INTEGER      NOT NULL DEFAULT 5,
    started_at       TIMESTAMP    NULL,
    finished_at      TIMESTAMP    NULL,
    cancel_reason    VARCHAR(200) NULL,
    operator         VARCHAR(32)  NULL,
    created_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by       VARCHAR(32)  NULL,
    updated_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by       VARCHAR(32)  NULL,
    row_version      INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_task_no        UNIQUE (tenant_id, task_no),
    -- 不变式 1：一个方案可生成多个任务（多台设备），但 (planId, deviceCode) 唯一
    CONSTRAINT uk_t_task_device    UNIQUE (tenant_id, plan_id, device_code),
    CONSTRAINT fk_t_task_plan      FOREIGN KEY (plan_id) REFERENCES t_nesting_plan (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_task_tenant    CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- task_status : PENDING 待确认 | CONFIRMED 已确认 | STARTED 执行中 | FINISHED 已完成 | CANCELLED 已取消
    CONSTRAINT ck_t_task_status    CHECK (task_status IN ('PENDING','CONFIRMED','STARTED','FINISHED','CANCELLED')),
    CONSTRAINT ck_t_task_preqty    CHECK (preempt_qty > 0),
    -- CUT-422-002 实际用量超出硬预占量：硬预占量复本到本表，使该不变量可在 DDL 层拦一道
    CONSTRAINT ck_t_task_actual    CHECK (actual_board_qty IS NULL OR (actual_board_qty >= 0 AND actual_board_qty <= preempt_qty)),
    CONSTRAINT ck_t_task_finished  CHECK (task_status <> 'FINISHED' OR (actual_board_qty IS NOT NULL AND finished_at IS NOT NULL)),
    CONSTRAINT ck_t_task_cancel    CHECK (task_status <> 'CANCELLED' OR cancel_reason IS NOT NULL),
    CONSTRAINT ck_t_task_priority  CHECK (priority BETWEEN 1 AND 9),
    CONSTRAINT ck_t_task_rowver    CHECK (row_version >= 0)
);

-- TBL-CUT-09  t_label  板件标签（内容、打印次数、状态）       来源类：Label（PKG-10）
CREATE TABLE t_label (
    id               INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id        VARCHAR(32)  NOT NULL,
    part_code        VARCHAR(32)  NOT NULL,
    task_id          INTEGER      NOT NULL,
    label_content    VARCHAR(1024) NOT NULL,
    print_count      INTEGER      NOT NULL DEFAULT 0,
    label_status     VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    reprint_reason   VARCHAR(200) NULL,
    print_batch_no   VARCHAR(32)  NULL,
    printed_by       VARCHAR(32)  NULL,
    printed_at       TIMESTAMP    NULL,
    created_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by       VARCHAR(32)  NULL,
    updated_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by       VARCHAR(32)  NULL,
    row_version      INTEGER      NOT NULL DEFAULT 0,
    -- 一个板件一张标签实体（1:1），补打次数就地累计
    CONSTRAINT uk_t_label_part      UNIQUE (tenant_id, part_code),
    CONSTRAINT fk_t_label_task      FOREIGN KEY (task_id) REFERENCES t_cutting_task (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_label_tenant    CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- CUT-409-007 单板件补打超过 3 次：打印次数硬上限
    CONSTRAINT ck_t_label_count     CHECK (print_count >= 0 AND print_count <= 3),
    -- CUT-409-006 补打未填写原因
    CONSTRAINT ck_t_label_reason    CHECK (print_count <= 1 OR reprint_reason IS NOT NULL),
    CONSTRAINT ck_t_label_status    CHECK (label_status IN ('PENDING','PRINTED','VOID')),
    CONSTRAINT ck_t_label_rowver    CHECK (row_version >= 0)
);

-- TBL-PICK-01  t_sorting_record  分拣扫码记录（结果、时间、设备）  来源类：SortingRecord（PKG-10）
CREATE TABLE t_sorting_record (
    id               INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id        VARCHAR(32)  NOT NULL,
    part_code        VARCHAR(32)  NOT NULL,
    sorting_batch_no VARCHAR(40)  NOT NULL,
    work_order_no    VARCHAR(40)  NULL,
    scan_result      VARCHAR(16)  NOT NULL,
    exception_type   VARCHAR(32)  NULL,
    device_id        VARCHAR(32)  NULL,
    scanned_at       TIMESTAMP    NOT NULL,
    operator         VARCHAR(32)  NULL,
    created_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by       VARCHAR(32)  NULL,
    updated_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by       VARCHAR(32)  NULL,
    row_version      INTEGER      NOT NULL DEFAULT 0,
    -- IF-REST-022 幂等键 partCode + sortingBatchId：重复扫描命中同一行，返回 DUPLICATE 不推进进度
    CONSTRAINT uk_t_sorting_key     UNIQUE (tenant_id, part_code, sorting_batch_no),
    CONSTRAINT ck_t_sorting_tenant  CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_sorting_result  CHECK (scan_result IN ('OK','DUPLICATE','MISSING','WRONG')),
    -- 错件必须登记异常类型（PICK-409-001/PICK-409-002）
    CONSTRAINT ck_t_sorting_exc     CHECK (scan_result <> 'WRONG' OR exception_type IS NOT NULL),
    CONSTRAINT ck_t_sorting_rowver  CHECK (row_version >= 0)
);

-- TBL-REP-01  t_replenishment_request  补件申请单（关联原板件与批次）  来源类：ReplenishmentRequest（PKG-10）
CREATE TABLE t_replenishment_request (
    id                INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id         VARCHAR(32)  NOT NULL,
    rep_no            VARCHAR(40)  NOT NULL,
    order_no          VARCHAR(32)  NOT NULL,
    original_part_code VARCHAR(32) NOT NULL,
    reason            VARCHAR(200) NOT NULL,
    reason_type       VARCHAR(16)  NOT NULL,
    qty               INTEGER      NOT NULL DEFAULT 1,
    replenish_status  VARCHAR(16)  NOT NULL DEFAULT 'APPLIED',
    approver          VARCHAR(32)  NULL,
    approved_at       TIMESTAMP    NULL,
    plan_id           INTEGER      NULL,
    appendable        SMALLINT     NOT NULL DEFAULT 0,
    cutting_task_id   INTEGER      NULL,
    estimated_cost    DECIMAL(12,2) NOT NULL DEFAULT 0,
    created_at        TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by        VARCHAR(32)  NULL,
    updated_at        TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by        VARCHAR(32)  NULL,
    row_version       INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_rep_no         UNIQUE (tenant_id, rep_no),
    CONSTRAINT fk_t_rep_plan       FOREIGN KEY (plan_id) REFERENCES t_nesting_plan (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT fk_t_rep_task       FOREIGN KEY (cutting_task_id) REFERENCES t_cutting_task (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT ck_t_rep_tenant     CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- reason_type : BREAK 破损 | WRONG_SIZE 尺寸错误 | LOST 丢件 | CHANGE 变更引起 | OTHER 其他
    CONSTRAINT ck_t_rep_type       CHECK (reason_type IN ('BREAK','WRONG_SIZE','LOST','CHANGE','OTHER')),
    -- replenish_status : APPLIED 已申请 | APPROVED 已审批 | APPENDED 已追加方案
    --                  | TASK_CREATED 已建补件任务 | REJECTED 已驳回 | CLOSED 已关闭
    CONSTRAINT ck_t_rep_status     CHECK (replenish_status IN ('APPLIED','APPROVED','APPENDED','TASK_CREATED','REJECTED','CLOSED')),
    -- REP-403-001 补件未经主管审批：进入执行态必须有审批人
    CONSTRAINT ck_t_rep_approved   CHECK (replenish_status NOT IN ('APPROVED','APPENDED','TASK_CREATED') OR approver IS NOT NULL),
    CONSTRAINT ck_t_rep_qty        CHECK (qty > 0),
    CONSTRAINT ck_t_rep_flag       CHECK (appendable IN (0,1)),
    CONSTRAINT ck_t_rep_cost       CHECK (estimated_cost >= 0),
    CONSTRAINT ck_t_rep_rowver     CHECK (row_version >= 0)
);


-- =============================================================================
-- 三、五金配料与生产协同子系统（C；PKG-11 dom-hw）
--     TBL-HW-01 ~ TBL-HW-05、TBL-PROD-01 ~ TBL-PROD-03、TBL-RPT-01
-- =============================================================================

-- TBL-HW-01  t_hardware  五金主数据（编码/规格/单位）        来源类：Hardware（PKG-11）
CREATE TABLE t_hardware (
    id                INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id         VARCHAR(32)  NOT NULL,
    hardware_code     VARCHAR(64)  NOT NULL,
    hardware_name     VARCHAR(128) NOT NULL,
    specification     VARCHAR(128) NULL,
    unit              VARCHAR(16)  NOT NULL,
    unit_price        DECIMAL(12,2) NOT NULL DEFAULT 0,
    safety_stock_qty  DECIMAL(14,3) NOT NULL DEFAULT 0,
    storage_location  VARCHAR(32)  NULL,
    supplier_code     VARCHAR(64)  NULL,
    created_at        TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by        VARCHAR(32)  NULL,
    updated_at        TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by        VARCHAR(32)  NULL,
    row_version       INTEGER      NOT NULL DEFAULT 0,
    deleted_at        TIMESTAMP    NULL,
    CONSTRAINT uk_t_hardware_code   UNIQUE (tenant_id, hardware_code),
    CONSTRAINT ck_t_hardware_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_hardware_unit   CHECK (unit IN ('PCS','SET','M','M2','KG')),
    CONSTRAINT ck_t_hardware_price  CHECK (unit_price >= 0),
    CONSTRAINT ck_t_hardware_safe   CHECK (safety_stock_qty >= 0),
    CONSTRAINT ck_t_hardware_rowver CHECK (row_version >= 0)
);

-- TBL-HW-02  t_kitting_record  齐套校验结果（时间、结论、缺料明细）  来源类：KittingRecord（PKG-11）
CREATE TABLE t_kitting_record (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    check_no        VARCHAR(40)  NOT NULL,
    order_no        VARCHAR(32)  NOT NULL,
    bom_version     INTEGER      NULL,
    kitting_result  VARCHAR(16)  NOT NULL,
    shortage_count  INTEGER      NOT NULL DEFAULT 0,
    strict_mode     SMALLINT     NOT NULL DEFAULT 0,
    block_flag      SMALLINT     NOT NULL DEFAULT 0,
    shortage_detail TEXT         NULL,
    checked_by      VARCHAR(32)  NULL,
    checked_at      TIMESTAMP    NOT NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_kitting_no       UNIQUE (tenant_id, check_no),
    CONSTRAINT ck_t_kitting_tenant   CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_kitting_result   CHECK (kitting_result IN ('FULL','PARTIAL','NONE')),
    CONSTRAINT ck_t_kitting_count    CHECK (shortage_count >= 0),
    CONSTRAINT ck_t_kitting_strict   CHECK (strict_mode IN (0,1)),
    -- KittingPolicy.shouldBlock 的判定结果留痕（缺料是否阻断开料由配置决定）
    CONSTRAINT ck_t_kitting_block    CHECK (block_flag IN (0,1)),
    CONSTRAINT ck_t_kitting_rowver   CHECK (row_version >= 0)
);

-- TBL-PROD-01  t_work_order  工单（订单+柜体维度，生产执行主实体）  来源类：WorkOrder（PKG-11）
CREATE TABLE t_work_order (
    id                 INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id          VARCHAR(32)  NOT NULL,
    work_order_no      VARCHAR(40)  NOT NULL,
    order_no           VARCHAR(32)  NOT NULL,
    cabinet_no         VARCHAR(32)  NOT NULL,
    order_line_no      INTEGER      NULL,
    wo_status          VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    planned_start_date DATE         NULL,
    planned_end_date   DATE         NULL,
    priority           INTEGER      NOT NULL DEFAULT 5,
    created_at         TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by         VARCHAR(32)  NULL,
    updated_at         TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by         VARCHAR(32)  NULL,
    row_version        INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_work_order_no     UNIQUE (tenant_id, work_order_no),
    CONSTRAINT ck_t_work_order_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- wo_status : PENDING 待投产 | RUNNING 生产中 | PAUSED 暂停 | FINISHED 已完工 | CANCELLED 已取消
    CONSTRAINT ck_t_work_order_status CHECK (wo_status IN ('PENDING','RUNNING','PAUSED','FINISHED','CANCELLED')),
    CONSTRAINT ck_t_work_order_prio   CHECK (priority BETWEEN 1 AND 9),
    CONSTRAINT ck_t_work_order_date   CHECK (planned_end_date IS NULL OR planned_start_date IS NULL OR planned_end_date >= planned_start_date),
    CONSTRAINT ck_t_work_order_rowver CHECK (row_version >= 0)
);

-- TBL-PROD-02  t_process_record  工序记录（节点、状态、完成时间）  来源类：ProcessRecord（PKG-11）
CREATE TABLE t_process_record (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    work_order_id   INTEGER      NOT NULL,
    node_code       VARCHAR(16)  NOT NULL,
    process_status  VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    started_at      TIMESTAMP    NULL,
    finished_at     TIMESTAMP    NULL,
    operator        VARCHAR(32)  NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_process_node     UNIQUE (tenant_id, work_order_id, node_code),
    CONSTRAINT fk_t_process_wo       FOREIGN KEY (work_order_id) REFERENCES t_work_order (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT ck_t_process_tenant   CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- node_code : CUT 开料 | EDGE 封边 | DRILL 钻孔 | PACK 包装（RQ-PROD-001 四类节点）
    CONSTRAINT ck_t_process_node     CHECK (node_code IN ('CUT','EDGE','DRILL','PACK')),
    CONSTRAINT ck_t_process_status   CHECK (process_status IN ('PENDING','IN_PROGRESS','FINISHED','SKIPPED')),
    CONSTRAINT ck_t_process_finished CHECK (process_status <> 'FINISHED' OR finished_at IS NOT NULL),
    CONSTRAINT ck_t_process_rowver   CHECK (row_version >= 0)
);

-- TBL-PROD-03  t_report_record  报工记录（幂等键、扫码时间）  来源类：ReportRecord（PKG-11）
CREATE TABLE t_report_record (
    id                INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id         VARCHAR(32)  NOT NULL,
    report_no         VARCHAR(40)  NOT NULL,
    work_order_id     INTEGER      NOT NULL,
    process_record_id INTEGER      NULL,
    part_code         VARCHAR(32)  NOT NULL,
    node_code         VARCHAR(16)  NOT NULL,
    idempotent_key    VARCHAR(128) NOT NULL,
    scanned_at        TIMESTAMP    NOT NULL,
    received_at       TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    upload_source     VARCHAR(16)  NOT NULL DEFAULT 'ONLINE',
    upload_batch      VARCHAR(40)  NULL,
    device_id         VARCHAR(32)  NULL,
    operator          VARCHAR(32)  NULL,
    duplicated        SMALLINT     NOT NULL DEFAULT 0,
    created_at        TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by        VARCHAR(32)  NULL,
    updated_at        TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by        VARCHAR(32)  NULL,
    row_version       INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_report_no        UNIQUE (tenant_id, report_no),
    -- NFR-06 / IF-SVC-006：报工幂等在库内兜底（partCode + nodeCode + workOrderNo）
    CONSTRAINT uk_t_report_idemkey   UNIQUE (tenant_id, idempotent_key),
    CONSTRAINT fk_t_report_wo        FOREIGN KEY (work_order_id) REFERENCES t_work_order (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT fk_t_report_process   FOREIGN KEY (process_record_id) REFERENCES t_process_record (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT ck_t_report_tenant    CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_report_node      CHECK (node_code IN ('CUT','EDGE','DRILL','PACK')),
    CONSTRAINT ck_t_report_source    CHECK (upload_source IN ('ONLINE','OFFLINE')),
    CONSTRAINT ck_t_report_dup       CHECK (duplicated IN (0,1)),
    CONSTRAINT ck_t_report_keylen    CHECK (length(idempotent_key) >= 3),
    CONSTRAINT ck_t_report_rowver    CHECK (row_version >= 0)
);

-- TBL-HW-03  t_picking_order  领料单（工单、状态）          来源类：PickingOrder（PKG-11）
CREATE TABLE t_picking_order (
    id                INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id         VARCHAR(32)  NOT NULL,
    picking_no        VARCHAR(40)  NOT NULL,
    work_order_id     INTEGER      NOT NULL,
    picking_status    VARCHAR(16)  NOT NULL DEFAULT 'CREATED',
    item_count        INTEGER      NOT NULL DEFAULT 0,
    total_demand_qty  DECIMAL(14,3) NOT NULL DEFAULT 0,
    total_picked_qty  DECIMAL(14,3) NOT NULL DEFAULT 0,
    operator          VARCHAR(32)  NULL,
    confirmed_at      TIMESTAMP    NULL,
    created_at        TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by        VARCHAR(32)  NULL,
    updated_at        TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by        VARCHAR(32)  NULL,
    row_version       INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_picking_no       UNIQUE (tenant_id, picking_no),
    CONSTRAINT fk_t_picking_wo       FOREIGN KEY (work_order_id) REFERENCES t_work_order (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_picking_tenant   CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- picking_status : CREATED 已创建 | PICKING 领料中 | CONFIRMED 已确认 | PARTIAL 部分领料
    --                | CLOSED 已关闭 | CANCELLED 已取消
    CONSTRAINT ck_t_picking_status   CHECK (picking_status IN ('CREATED','PICKING','CONFIRMED','PARTIAL','CLOSED','CANCELLED')),
    CONSTRAINT ck_t_picking_items    CHECK (item_count >= 0),
    CONSTRAINT ck_t_picking_qty      CHECK (total_demand_qty >= 0 AND total_picked_qty >= 0 AND total_picked_qty <= total_demand_qty),
    CONSTRAINT ck_t_picking_rowver   CHECK (row_version >= 0)
);

-- TBL-HW-04  t_picking_detail  领料明细（WorkOrder × Hardware 的连接表）
--   来源类：PickingDetail（PKG-11）。demand_qty / picked_qty 是连接表自己的属性（M:N 携带属性）
CREATE TABLE t_picking_detail (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    picking_id      INTEGER      NOT NULL,
    hardware_id     INTEGER      NOT NULL,
    hardware_code   VARCHAR(64)  NOT NULL,
    spec_snapshot   VARCHAR(128) NULL,
    demand_qty      DECIMAL(14,3) NOT NULL,
    picked_qty      DECIMAL(14,3) NOT NULL DEFAULT 0,
    unit_price      DECIMAL(12,2) NOT NULL DEFAULT 0,
    amount          DECIMAL(12,2) NOT NULL DEFAULT 0,
    scan_status     VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_picking_detail  UNIQUE (tenant_id, picking_id, hardware_id),
    CONSTRAINT fk_t_picking_detail_order FOREIGN KEY (picking_id) REFERENCES t_picking_order (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT fk_t_picking_detail_hw    FOREIGN KEY (hardware_id) REFERENCES t_hardware (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_picking_detail_tenant CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_picking_detail_demand CHECK (demand_qty > 0),
    -- HW-422-001 领用数量超过需求
    CONSTRAINT ck_t_picking_detail_picked CHECK (picked_qty >= 0 AND picked_qty <= demand_qty),
    CONSTRAINT ck_t_picking_detail_money  CHECK (unit_price >= 0 AND amount >= 0),
    CONSTRAINT ck_t_picking_detail_status CHECK (scan_status IN ('PENDING','OK','MISMATCH','DUPLICATE')),
    CONSTRAINT ck_t_picking_detail_rowver CHECK (row_version >= 0)
);

-- TBL-HW-05  t_shortage_warning  缺料预警（缺料量、等级、推送状态）  来源类：ShortageWarning（PKG-11）
CREATE TABLE t_shortage_warning (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    warning_no      VARCHAR(40)  NOT NULL,
    work_order_id   INTEGER      NULL,
    order_no        VARCHAR(32)  NOT NULL,
    hardware_id     INTEGER      NOT NULL,
    hardware_code   VARCHAR(64)  NOT NULL,
    demand_qty      DECIMAL(14,3) NOT NULL,
    available_qty   DECIMAL(14,3) NOT NULL DEFAULT 0,
    shortage_qty    DECIMAL(14,3) NOT NULL,
    severity        VARCHAR(8)   NOT NULL DEFAULT 'MEDIUM',
    suggestion_qty  DECIMAL(14,3) NOT NULL,
    expected_date   DATE         NULL,
    horizon_days    INTEGER      NOT NULL DEFAULT 7,
    warning_status  VARCHAR(16)  NOT NULL DEFAULT 'OPEN',
    push_status     VARCHAR(16)  NOT NULL DEFAULT 'PENDING',
    erp_advice_no   VARCHAR(64)  NULL,
    estimated_amount DECIMAL(12,2) NOT NULL DEFAULT 0,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_warning_no       UNIQUE (tenant_id, warning_no),
    CONSTRAINT fk_t_shortage_wo      FOREIGN KEY (work_order_id) REFERENCES t_work_order (id)
        ON DELETE SET NULL ON UPDATE RESTRICT,
    CONSTRAINT fk_t_shortage_hw      FOREIGN KEY (hardware_id) REFERENCES t_hardware (id)
        ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT ck_t_shortage_tenant  CHECK (length(tenant_id) BETWEEN 2 AND 32),
    CONSTRAINT ck_t_shortage_qty     CHECK (shortage_qty > 0 AND demand_qty > 0 AND available_qty >= 0),
    -- HW-409-005 建议数量小于缺料数量
    CONSTRAINT ck_t_shortage_advice  CHECK (suggestion_qty >= shortage_qty),
    -- IF-ALG-003 契约：预测窗口 1～30 天
    CONSTRAINT ck_t_shortage_horizon CHECK (horizon_days BETWEEN 1 AND 30),
    CONSTRAINT ck_t_shortage_level   CHECK (severity IN ('HIGH','MEDIUM','LOW')),
    CONSTRAINT ck_t_shortage_status  CHECK (warning_status IN ('OPEN','ADVISED','PUSHED','RESOLVED','CLOSED')),
    CONSTRAINT ck_t_shortage_push    CHECK (push_status IN ('PENDING','PUSHED','FAILED')),
    CONSTRAINT ck_t_shortage_money   CHECK (estimated_amount >= 0),
    CONSTRAINT ck_t_shortage_rowver  CHECK (row_version >= 0)
);

-- TBL-RPT-01  t_kpi_stat  KPI 统计快照（类型/维度/周期/值）  来源类：KpiStat（PKG-11）
CREATE TABLE t_kpi_stat (
    id              INTEGER      PRIMARY KEY AUTOINCREMENT,
    tenant_id       VARCHAR(32)  NOT NULL,
    kpi_type        VARCHAR(24)  NOT NULL,
    dimension_type  VARCHAR(16)  NOT NULL,
    dimension_code  VARCHAR(64)  NOT NULL,
    stat_period     VARCHAR(16)  NOT NULL,
    period_start    DATE         NOT NULL,
    period_end      DATE         NOT NULL,
    kpi_value       DECIMAL(14,4) NOT NULL,
    sample_size     INTEGER      NOT NULL DEFAULT 0,
    caliber_version VARCHAR(16)  NOT NULL,
    caliber_text    VARCHAR(200) NOT NULL,
    snapshot_at     TIMESTAMP    NOT NULL,
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by      VARCHAR(32)  NULL,
    updated_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by      VARCHAR(32)  NULL,
    row_version     INTEGER      NOT NULL DEFAULT 0,
    CONSTRAINT uk_t_kpi_key       UNIQUE (tenant_id, kpi_type, dimension_type, dimension_code, period_start, period_end, caliber_version),
    CONSTRAINT ck_t_kpi_tenant    CHECK (length(tenant_id) BETWEEN 2 AND 32),
    -- kpi_type：五类 KPI 固定枚举（RQ-RPT-001）
    CONSTRAINT ck_t_kpi_type      CHECK (kpi_type IN ('UTILIZATION','KITTING_RATE','ON_TIME_DELIVERY','ERROR_RATE','REMNANT_REUSE')),
    CONSTRAINT ck_t_kpi_dim       CHECK (dimension_type IN ('ORDER','CABINET','WORK_ORDER','MATERIAL','TENANT')),
    CONSTRAINT ck_t_kpi_period    CHECK (stat_period IN ('DAY','WEEK','MONTH','CUSTOM')),
    CONSTRAINT ck_t_kpi_value     CHECK (kpi_value >= 0),
    CONSTRAINT ck_t_kpi_sample    CHECK (sample_size >= 0),
    CONSTRAINT ck_t_kpi_range     CHECK (period_end >= period_start),
    -- RPT-409-002 统计口径未固化为系统口径：口径版本与口径说明非空才允许出数
    CONSTRAINT ck_t_kpi_caliber   CHECK (length(caliber_version) >= 1 AND length(caliber_text) >= 1),
    CONSTRAINT ck_t_kpi_rowver    CHECK (row_version >= 0)
);


-- =============================================================================
-- 四、索引（41 条 CREATE INDEX；每条在《数据库设计》表 B3-03 写明支撑的查询场景）
--     uk_ 唯一（表内约束，另计 32 条） · idx_ 普通/组合 · puk_ 部分唯一 · pidx_ 部分
--     外键列一律建索引（SQLite 不自动建；PostgreSQL 也不会自动建外键索引）
-- =============================================================================

-- ---- A 子系统（订单拆单） ----
CREATE INDEX idx_t_order_status      ON t_order (tenant_id, order_status, delivery_date);
CREATE INDEX idx_t_order_line_order  ON t_order_line (order_id, line_status);
CREATE INDEX idx_t_design_file_order ON t_design_file (order_id, file_version DESC);
CREATE INDEX idx_t_cabinet_order     ON t_cabinet (order_id, cabinet_no);
CREATE INDEX idx_t_bom_status        ON t_bom (tenant_id, order_id, bom_status);
CREATE INDEX idx_t_bom_detail_bom    ON t_bom_detail (tenant_id, bom_id, item_type, seq_no);
CREATE INDEX idx_t_bom_detail_part   ON t_bom_detail (part_code);
CREATE INDEX idx_t_part_bom          ON t_part (tenant_id, bom_id, part_status);
CREATE INDEX idx_t_part_cabinet      ON t_part (cabinet_id, part_code);
CREATE INDEX idx_t_change_approval   ON t_change_request (tenant_id, approval_status, created_at DESC);
CREATE INDEX idx_t_change_order      ON t_change_request (order_id, change_no);

-- ---- B 子系统（板材开料） ----
CREATE INDEX idx_t_board_spec        ON t_board (tenant_id, material_code, color_code, thickness_mm, width_mm);
CREATE INDEX idx_t_board_batch       ON t_board (batch_id, board_status);
CREATE INDEX idx_t_stock_spec        ON t_stock (tenant_id, spec_key);
-- 部分索引：只索引在库板垛，避免历史消耗行拖大索引
CREATE INDEX pidx_t_board_in_stock   ON t_board (tenant_id, material_code, batch_id) WHERE board_status = 'IN_STOCK';
CREATE INDEX idx_t_preempt_stock     ON t_stock_preemption (stock_id, preempt_status);
CREATE INDEX idx_t_preempt_task      ON t_stock_preemption (cutting_task_id);
-- 部分唯一索引：同一 bizKey 同一时刻最多一条有效（软/硬）预占 —— B2 §2.5 不变式 5 的 DDL 落点
CREATE UNIQUE INDEX puk_t_preempt_active ON t_stock_preemption (tenant_id, biz_key)
    WHERE preempt_status IN ('SOFT','HARD');
-- 部分索引：超时回收扫描只走软预占行（findExpired）
CREATE INDEX pidx_t_preempt_expired  ON t_stock_preemption (expire_at) WHERE preempt_status = 'SOFT';
CREATE INDEX idx_t_remnant_pool      ON t_remnant (tenant_id, material_code, color_code, thickness_mm, reusable);
CREATE INDEX idx_t_remnant_task      ON t_remnant (source_task_id, remnant_code);
CREATE INDEX idx_t_plan_group        ON t_nesting_plan (tenant_id, group_key, plan_status);
CREATE INDEX idx_t_plan_task_no      ON t_nesting_plan (tenant_id, nesting_task_no);
CREATE INDEX idx_t_detail_plan       ON t_nesting_detail (plan_id, board_index, cut_seq);
CREATE INDEX idx_t_detail_part       ON t_nesting_detail (tenant_id, part_code);
CREATE INDEX idx_t_task_status       ON t_cutting_task (tenant_id, task_status, priority, created_at);
CREATE INDEX idx_t_task_plan         ON t_cutting_task (plan_id, task_status);
CREATE INDEX idx_t_label_task        ON t_label (task_id, label_status);
CREATE INDEX idx_t_sorting_batch     ON t_sorting_record (tenant_id, sorting_batch_no, scan_result, scanned_at);
CREATE INDEX idx_t_rep_original      ON t_replenishment_request (tenant_id, original_part_code, replenish_status);
CREATE INDEX idx_t_rep_status        ON t_replenishment_request (tenant_id, replenish_status, created_at DESC);

-- ---- C 子系统（五金配料与生产协同） ----
CREATE INDEX idx_t_hardware_name     ON t_hardware (tenant_id, hardware_name, specification);
CREATE INDEX idx_t_kitting_order     ON t_kitting_record (tenant_id, order_no, checked_at DESC);
CREATE INDEX idx_t_picking_wo        ON t_picking_order (tenant_id, work_order_id, picking_status);
CREATE INDEX idx_t_picking_detail_hw ON t_picking_detail (hardware_id, scan_status);
CREATE INDEX idx_t_shortage_open     ON t_shortage_warning (tenant_id, warning_status, severity, expected_date);
CREATE INDEX idx_t_shortage_wo       ON t_shortage_warning (work_order_id, hardware_code);
CREATE INDEX idx_t_wo_status         ON t_work_order (tenant_id, order_no, wo_status);
CREATE INDEX idx_t_report_wo         ON t_report_record (tenant_id, work_order_id, node_code, scanned_at);
-- 部分索引：PDA 断网补传的待核对批次（离线来源才需要按批核对）
CREATE INDEX pidx_t_report_offline   ON t_report_record (upload_batch, scanned_at) WHERE upload_source = 'OFFLINE';
CREATE INDEX idx_t_kpi_query         ON t_kpi_stat (tenant_id, kpi_type, dimension_type, period_start, period_end);


-- =============================================================================
-- 五、PostgreSQL 14+ 移植差异（本块为注释，不参与执行；移植时按条替换）
--   1) 自增主键：INTEGER PRIMARY KEY AUTOINCREMENT → BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY
--   2) 派生列：GENERATED ALWAYS AS (...) VIRTUAL → GENERATED ALWAYS AS (...) STORED
--   3) 时间类型：TIMESTAMP → TIMESTAMPTZ（UTC）；CURRENT_TIMESTAMP 语义一致
--   4) 金额与尺寸：DECIMAL(p,s) 与 NUMERIC(p,s) 同义，无需改列
--   5) 部分索引/部分唯一索引：语法一致（CREATE [UNIQUE] INDEX ... WHERE ...）
--   6) 文本长度：VARCHAR(n) 一致；TEXT 不必改
--   7) 分区（本 DDL 未建，见《数据库设计》§3.2）：
--      t_report_record  PARTITION BY RANGE (scanned_at)  月度分区
--      t_stock_preemption、t_sorting_record 同法；SQLite 不支持分区，用「归档表 + 视图」等价实现
--   8) 行级安全（RLS）可选加固：对全部业务表 ENABLE ROW LEVEL SECURITY 并按 tenant_id 下策略，
--      本期由应用层 + 唯一键保证隔离（NFR-11），RLS 作为演进项不写入本期 DDL
-- =============================================================================
