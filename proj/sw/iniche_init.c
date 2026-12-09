// -std=c99
// MicroC/OS-II RTOS and Altera NicheStack TCP/IP Stack
// Recebe cabecalho (15 bytes) + pacotes de janelas 3x3 (9 bytes cada) ja fatiadas
// pelo Python e encaminha direto ao acelerador VHDL (que grava na BlockRAM do VGA).

#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdint.h>

#include "system.h"

#include "basic_io.h"
#include "dm9000a.h"
#include "LCD.h"

// Simple Socket Server definitions
#include "simple_socket_server.h"
#include "alt_error_handler.h"

#include "altera_avalon_pio_regs.h"
#include "io.h"
#include "includes.h"

// NicheStack definitions
#include "osport.h"
#include "ipport.h"
#include "libport.h"
#include "tcpport.h"


// IP da maquina host (PC rodando o servidor FastAPI na porta 8003)
#define IP        "192.168.15.2"
#define PORT      8003
#define LCD_TEXT  "Proj PDI DE2"

// Base do componente Avalon-MM no system.h (gerado pelo SOPC Builder / Qsys)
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

// Bits de controle
#define HW_MODE_BINARIZE     0U
#define HW_MODE_CONV3X3      1U
#define HW_CTRL_RST_ADDR     (1U << 1)

#define HEADER_SIZE          15
#define WINDOW_BYTES         9
#define WINDOWS_PER_PACKET   222
#define PACKET_BUF_SIZE      (WINDOWS_PER_PACKET * WINDOW_BYTES)  // 1998 bytes <= 2000
#define MAX_PROC_DIM         330

#define FLAG_RESPOND         0x01


void SendTask(void *task_data);
void RecvTask(void *task_data);

int SocketFD;
char ack_msg[96] = "ok";

OS_STK SSSInitialTaskStk[TASK_STACKSIZE];

TK_OBJECT(to_recvtask);
TK_OBJECT(to_sendtask);

TK_ENTRY(RecvTask);
TK_ENTRY(SendTask);

OS_FLAG_GRP *flag_grp;

struct inet_taskinfo recvtask = {
    &to_recvtask,
    "recv task",
    RecvTask,
    10,
    APP_STACK_SIZE,
};
struct inet_taskinfo sendtask = {
    &to_sendtask,
    "send task",
    SendTask,
    6,
    APP_STACK_SIZE,
};


static inline uint32_t hw_pack_3bytes(uint8_t b0, uint8_t b1, uint8_t b2)
{
    return ((uint32_t)b0) |
           ((uint32_t)b1 << 8) |
           ((uint32_t)b2 << 16);
}

static void hw_configure(uint8_t mode, uint8_t threshold, uint8_t shift,
                         uint16_t proc_width, uint16_t proc_height,
                         const int8_t kernel[9])
{
    uint32_t ctrl = ((uint32_t)CFG_CTRL_ID << 24) |
                    (((uint32_t)(shift & 0x0FU)) << 16) |
                    (((uint32_t)threshold) << 8) |
                    HW_CTRL_RST_ADDR |
                    ((uint32_t)(mode & 0x01U));

    // Grava dimensoes da imagem processada no Avalon e zera ponteiro da BlockRAM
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

static inline void hw_send_window(const uint8_t win9[9])
{
    IOWR_32DIRECT(HW_BASE, REG_WIN_ROW0_OFFSET, hw_pack_3bytes(win9[0], win9[1], win9[2]));
    IOWR_32DIRECT(HW_BASE, REG_WIN_ROW1_OFFSET, hw_pack_3bytes(win9[3], win9[4], win9[5]));
    IOWR_32DIRECT(HW_BASE, REG_WIN_ROW2_OFFSET, hw_pack_3bytes(win9[6], win9[7], win9[8]));
}

static int recv_exact(int fd, uint8_t *dst, uint32_t total_len)
{
    uint32_t got = 0;
    while (got < total_len)
    {
        int n = recv(fd, (char *)(dst + got), total_len - got, 0);
        if (n <= 0)
            return -1;
        got += (uint32_t)n;
    }
    return 0;
}


void SSSInitialTask(void *task_data)
{
    alt_iniche_init();
    netmain();

    while (!iniche_net_ready)
        TK_SLEEP(1);

    printf("\nPDI TCP Client starting up\n");

    LCD_Init();
    LCD_Show_Text(LCD_TEXT);

    INT8U err;
    flag_grp = OSFlagCreate(0x00, &err);

    SocketFD = socket(PF_INET, SOCK_STREAM, IPPROTO_TCP);

    struct sockaddr_in sa;
    memset(&sa, 0, sizeof sa);
    sa.sin_family = AF_INET;
    sa.sin_port = htons(PORT);
    (void)inet_pton(AF_INET, IP, &sa.sin_addr);

    if (connect(SocketFD, (struct sockaddr *)&sa, sizeof sa) == -1)
    {
        perror("Failed to connect");
        close(SocketFD);
        exit(EXIT_FAILURE);
    }

    TK_NEWTASK(&recvtask);
    TK_NEWTASK(&sendtask);

    SSSCreateOSDataStructs();
    SSSCreateTasks();

    INT8U error_code = OSTaskDel(OS_PRIO_SELF);
    alt_uCOSIIErrorHandler(error_code, 0);
    while (1);
}


void RecvTask(void *task_data)
{
    uint8_t header[HEADER_SIZE];
    uint8_t pkt_buf[PACKET_BUF_SIZE];
    INT8U err;

    while (1)
    {
        // 1) Recebe cabecalho fixo de 15 bytes do frame
        if (recv_exact(SocketFD, header, HEADER_SIZE) < 0)
        {
            perror("recv(header)");
            break;
        }

        uint8_t  mode   = header[0];
        uint8_t  param  = header[1];
        uint16_t proc_w = (uint16_t)header[2] | ((uint16_t)header[3] << 8);
        uint16_t proc_h = (uint16_t)header[4] | ((uint16_t)header[5] << 8);

        int8_t kernel[9];
        for (int k = 0; k < 9; k++)
            kernel[k] = (int8_t)header[6 + k];

        uint8_t threshold = (mode == HW_MODE_BINARIZE) ? param : 0;
        uint8_t shift     = (mode == HW_MODE_CONV3X3)  ? (param & 0x0FU) : 0;

        if (proc_w == 0 || proc_w > MAX_PROC_DIM ||
            proc_h == 0 || proc_h > MAX_PROC_DIM)
        {
            printf("Dimensoes invalidas: %ux%u\n", proc_w, proc_h);
            break;
        }

        // 2) Grava dimensoes processadas e parametros nos registradores Avalon
        hw_configure(mode, threshold, shift, proc_w, proc_h, kernel);

        // 3) Recebe pacotes de janelas 3x3 (9 bytes por janela) e envia direto ao VHDL
        uint32_t total_windows = (uint32_t)proc_w * (uint32_t)proc_h;
        uint32_t remaining     = total_windows;
        int      stream_err    = 0;

        while (remaining > 0)
        {
            uint32_t batch_wins  = (remaining > WINDOWS_PER_PACKET)
                                 ? WINDOWS_PER_PACKET
                                 : remaining;
            uint32_t batch_bytes = batch_wins * WINDOW_BYTES;

            if (recv_exact(SocketFD, pkt_buf, batch_bytes) < 0)
            {
                perror("recv(windows)");
                stream_err = 1;
                break;
            }

            for (uint32_t w = 0; w < batch_wins; w++)
                hw_send_window(&pkt_buf[w * WINDOW_BYTES]);

            remaining -= batch_wins;
        }

        if (stream_err)
            break;

        // 4) Confere no proprio VHDL as dimensoes e quantos pixels foram gravados na BlockRAM!
        uint32_t hw_dims  = IORD_32DIRECT(HW_BASE, REG_CFG_OFFSET);
        uint16_t hw_w     = (uint16_t)(hw_dims & 0xFFFFU);
        uint16_t hw_h     = (uint16_t)((hw_dims >> 16) & 0xFFFFU);
        uint32_t hw_count = IORD_32DIRECT(HW_BASE, REG_WIN_ROW0_OFFSET);

        snprintf(ack_msg, sizeof(ack_msg),
                 "ok (HW Avalon: %ux%u, BRAM gravados: %lu px)",
                 hw_w, hw_h, (unsigned long)hw_count);

        printf("%s\n", ack_msg);

        OSFlagPost(flag_grp, FLAG_RESPOND, OS_FLAG_SET, &err);
    }

    close(SocketFD);
    INT8U error_code = OSTaskDel(OS_PRIO_SELF);
    alt_uCOSIIErrorHandler(error_code, 0);
    while (1);
}


void SendTask(void *task_data)
{
    INT8U err;

    while (1)
    {
        (void)OSFlagPend(flag_grp,
                         FLAG_RESPOND,
                         OS_FLAG_WAIT_SET_ALL + OS_FLAG_CONSUME,
                         0,
                         &err);

        if (send(SocketFD, ack_msg, strlen(ack_msg), 0) < 0)
        {
            perror("send()");
            break;
        }
    }

    INT8U error_code = OSTaskDel(OS_PRIO_SELF);
    alt_uCOSIIErrorHandler(error_code, 0);
    while (1);
}


int main(int argc, char *argv[], char *envp[])
{
    DM9000A_INSTANCE(DM9000A_0, dm9000a_0);
    DM9000A_INIT    (DM9000A_0, dm9000a_0);

    OSTimeSet(0);

    INT8U error_code = OSTaskCreateExt(SSSInitialTask,
                                       NULL,
                                       (void *)&SSSInitialTaskStk[TASK_STACKSIZE],
                                       SSS_INITIAL_TASK_PRIORITY,
                                       SSS_INITIAL_TASK_PRIORITY,
                                       SSSInitialTaskStk,
                                       TASK_STACKSIZE,
                                       NULL,
                                       0);
    alt_uCOSIIErrorHandler(error_code, 0);

    OSStart();

    while (1);
    return -1;
}
