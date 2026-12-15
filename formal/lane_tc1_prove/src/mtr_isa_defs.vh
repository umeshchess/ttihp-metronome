// AUTO-GENERATED from spec/isa.yaml — DO NOT EDIT BY HAND
`ifndef MTR_ISA_DEFS_VH
`define MTR_ISA_DEFS_VH

`define MTR_WORD_W  32
`define MTR_IMEM_D  512
`define MTR_LANES   2

// Primary Opcodes [31:28]
`define OP_JMP      4'h0
`define OP_WAIT     4'h1
`define OP_SET      4'h2
`define OP_OUT      4'h3
`define OP_IN       4'h4
`define OP_MOV      4'h5
`define OP_ALU      4'h6
`define OP_FIFO     4'h7
`define OP_CRC      4'h8
`define OP_TXB      4'h9
`define OP_RXB      4'hA
`define OP_CALL     4'hB
`define OP_RET      4'hC
`define OP_XLANE    4'hD
`define OP_SYS      4'hE
`define OP_NOP      4'hF

// JMP conds
`define JMP_COND_ALWAYS         0
`define JMP_COND_X_DEC_NZ       1
`define JMP_COND_Y_DEC_NZ       2
`define JMP_COND_X_ZERO         3
`define JMP_COND_Y_ZERO         4
`define JMP_COND_PIN_HI         5
`define JMP_COND_PIN_LO         6
`define JMP_COND_FLAG_HI        7
`define JMP_COND_FLAG_LO        8
`define JMP_COND_OSR_E          9
`define JMP_COND_ISR_F          10
`define JMP_COND_TX_E           11
`define JMP_COND_RX_F           12
`define JMP_COND_TMR_EXP        13
`define JMP_COND_ALU_Z          14
`define JMP_COND_ALU_C          15
`define JMP_COND_TMO            16
`define JMP_COND_CRC_OK         17
`define JMP_COND_RXERR          18
`define JMP_COND_EOP            19

// WAIT srcs
`define WAIT_SRC_PIN_LVL        0
`define WAIT_SRC_PIN_RISE       1
`define WAIT_SRC_PIN_FALL       2
`define WAIT_SRC_PIN_EDGE       3
`define WAIT_SRC_FLAG           4
`define WAIT_SRC_XLANE_IRQ      5
`define WAIT_SRC_TIMER          6
`define WAIT_SRC_BTU_TICK       7

// SET dsts
`define SET_DST_PINS           0
`define SET_DST_PINDIRS        1
`define SET_DST_X              2
`define SET_DST_Y              3
`define SET_DST_FLAGS          4
`define SET_DST_TIMER          5
`define SET_DST_OSR            6

// OUT dsts
`define OUT_DST_PINS           0
`define OUT_DST_X              1
`define OUT_DST_Y              2
`define OUT_DST_NULL           3
`define OUT_DST_PINDIRS        4
`define OUT_DST_ISR            5

// IN srcs
`define IN_SRC_PINS           0
`define IN_SRC_X              1
`define IN_SRC_Y              2
`define IN_SRC_NULL           3
`define IN_SRC_OSR            4
`define IN_SRC_CRC            5
`define IN_SRC_RXSTAT         6

// MOV mops
`define MOV_MOP_NONE           0
`define MOV_MOP_INV            1
`define MOV_MOP_BITREV         2

// MOV regs
`define MOV_REG_X              0
`define MOV_REG_Y              1
`define MOV_REG_OSR            2
`define MOV_REG_ISR            3
`define MOV_REG_PINS           4
`define MOV_REG_TIMER          5
`define MOV_REG_STATUS         6

// ALU aops
`define ALU_AOP_ADD            0
`define ALU_AOP_SUB            1
`define ALU_AOP_AND            2
`define ALU_AOP_OR             3
`define ALU_AOP_XOR            4
`define ALU_AOP_SHL            5
`define ALU_AOP_SHR            6
`define ALU_AOP_CMP            7

// FIFO kinds
`define FIFO_KIND_PUSH_NB        0
`define FIFO_KIND_PUSH_BLK       1
`define FIFO_KIND_PUSH_IF_FULL   2
`define FIFO_KIND_PULL_NB        4
`define FIFO_KIND_PULL_BLK       5
`define FIFO_KIND_PULL_IF_EMPTY  6

// CRC subs
`define CRC_SUB_INIT           0
`define CRC_SUB_FEED_BIT       1
`define CRC_SUB_FEED_BYTE      2
`define CRC_SUB_TO_ISR         3
`define CRC_SUB_CHECK          4

// TXB srcs
`define TXB_SRC_OSR            0
`define TXB_SRC_ZERO           1
`define TXB_SRC_ONE            2
`define TXB_SRC_CRC_BIT        3
`define TXB_SRC_SYM_J          4
`define TXB_SRC_SYM_K          5
`define TXB_SRC_SYM_SE0        6
`define TXB_SRC_IDLE           7

// RXB dsts
`define RXB_DST_ISR            0
`define RXB_DST_NULL           1

// XLANE kinds
`define XLANE_KIND_IRQ_SET        0
`define XLANE_KIND_IRQ_CLR        1
`define XLANE_KIND_IRQ_WAIT       2
`define XLANE_KIND_SYNC           3

// SYS subs
`define SYS_SUB_HALT           0
`define SYS_SUB_SNAPSHOT       1
`define SYS_SUB_TRACE_MARK     2
`define SYS_SUB_BTU_CTL        3
`define SYS_SUB_FAULT          4

`endif // MTR_ISA_DEFS_VH
