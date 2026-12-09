#ifndef HW_REGS_H
#define HW_REGS_H

#include <stdint.h>
#include "io.h"
#include "system.h"

#ifdef VGA_USER_0_BASE
#define HW_BASE  VGA_USER_0_BASE
#else
#define HW_BASE  USER_0_BASE
#endif

// Offsets em bytes no barramento Avalon-MM (add * 4)
#define REG_CFG_OFFSET       0   // add = "00"
#define REG_WIN_ROW0_OFFSET  4   // add = "01"
#define REG_WIN_ROW1_OFFSET  8   // add = "10"
#define REG_WIN_ROW2_OFFSET  12  // add = "11" (dispara escrita automatica na BlockRAM!)

// Sub-registradores em REG_CFG_OFFSET (bits 31..24 de writedata)
#define CFG_CTRL_ID          0x00U
#define CFG_KERNEL_ROW0_ID   0x01U
#define CFG_KERNEL_ROW1_ID   0x02U
#define CFG_KERNEL_ROW2_ID   0x03U
#define CFG_WIDTH_ID         0x04U
#define CFG_HEIGHT_ID        0x05U

// Bits de controle em CFG_CTRL_ID
#define HW_MODE_BINARIZE     0U
#define HW_MODE_CONV3X3      1U
#define HW_CTRL_RST_ADDR     (1U << 1)

static inline uint32_t hw_pack_3bytes(uint8_t b0, uint8_t b1, uint8_t b2)
{
    return ((uint32_t)b0) |
           ((uint32_t)b1 << 8) |
           ((uint32_t)b2 << 16);
}

// Configura modo, threshold/shift, dimensoes da imagem processada (zera ponteiro da BRAM) e kernel
static inline void hw_configure(uint8_t mode, uint8_t threshold, uint8_t shift,
                                uint16_t proc_width, uint16_t proc_height,
                                const int8_t kernel[9])
{
    uint32_t ctrl = ((uint32_t)CFG_CTRL_ID << 24) |
                    (((uint32_t)(shift & 0x0FU)) << 16) |
                    (((uint32_t)threshold) << 8) |
                    HW_CTRL_RST_ADDR |
                    ((uint32_t)(mode & 0x01U));

    // Grava dimensoes da imagem processada no registrador do Avalon (tambem zera addr da BRAM)
    IOWR_32DIRECT(HW_BASE, REG_CFG_OFFSET, ((uint32_t)CFG_WIDTH_ID  << 24) | proc_width);
    IOWR_32DIRECT(HW_BASE, REG_CFG_OFFSET, ((uint32_t)CFG_HEIGHT_ID << 24) | proc_height);
    IOWR_32DIRECT(HW_BASE, REG_CFG_OFFSET, ctrl);

    IOWR_32DIRECT(HW_BASE, REG_CFG_OFFSET,
                  ((uint32_t)CFG_KERNEL_ROW0_ID << 24) |
                  hw_pack_3bytes((uint8_t)kernel[0], (uint8_t)kernel[1], (uint8_t)kernel[2]));

    IOWR_32DIRECT(HW_BASE, REG_CFG_OFFSET,
                  ((uint32_t)CFG_KERNEL_ROW1_ID << 24) |
                  hw_pack_3bytes((uint8_t)kernel[3], (uint8_t)kernel[4], (uint8_t)kernel[5]));

    IOWR_32DIRECT(HW_BASE, REG_CFG_OFFSET,
                  ((uint32_t)CFG_KERNEL_ROW2_ID << 24) |
                  hw_pack_3bytes((uint8_t)kernel[6], (uint8_t)kernel[7], (uint8_t)kernel[8]));
}

// Envia uma janela 3x3 (9 bytes contiguos); o proprio VHDL calcula e grava direto na BlockRAM!
static inline void hw_send_window(const uint8_t win9[9])
{
    IOWR_32DIRECT(HW_BASE, REG_WIN_ROW0_OFFSET, hw_pack_3bytes(win9[0], win9[1], win9[2]));
    IOWR_32DIRECT(HW_BASE, REG_WIN_ROW1_OFFSET, hw_pack_3bytes(win9[3], win9[4], win9[5]));
    IOWR_32DIRECT(HW_BASE, REG_WIN_ROW2_OFFSET, hw_pack_3bytes(win9[6], win9[7], win9[8]));
}

// Le as dimensoes processadas gravadas no Avalon: (height << 16) | width
static inline uint32_t hw_read_dimensions(void)
{
    return IORD_32DIRECT(HW_BASE, REG_CFG_OFFSET);
}

// Le quantos pixels ja foram gravados na BlockRAM desde o ultimo frame
static inline uint32_t hw_read_written_count(void)
{
    return IORD_32DIRECT(HW_BASE, REG_WIN_ROW0_OFFSET);
}

#endif // HW_REGS_H
