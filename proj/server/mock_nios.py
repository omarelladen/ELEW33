"""
Cliente TCP simulador do Nios II + VHDL + BlockRAM (DE2) para testar localmente o
recebimento do cabecalho (15 bytes) + pacotes de janelas 3x3 (9 bytes por janela)
e salvar em disco a imagem de 3 bits exatamente como sairia no monitor VGA.

Uso:
    uv run mock_nios.py
"""

import os
from pathlib import Path
import socket
import struct

import cv2
import numpy as np


SERVER_IP = os.getenv("SERVER_IP", "127.0.0.1")
SERVER_PORT = int(os.getenv("NIOS_PORT", "8003"))

WINDOW_BYTES = 9
WINDOWS_PER_PACKET = 222
OUT_PATH = Path(__file__).resolve().parent / "out_mock_vga.png"


def recv_exact(sock: socket.socket, n_bytes: int) -> bytes:
    chunks = bytearray()
    while len(chunks) < n_bytes:
        packet = sock.recv(n_bytes - len(chunks))
        if not packet:
            raise ConnectionError("Servidor encerrou a conexao")
        chunks.extend(packet)
    return bytes(chunks)


def main() -> None:
    print(f"[Mock DE2] Conectando em {SERVER_IP}:{SERVER_PORT} ...")
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.connect((SERVER_IP, SERVER_PORT))
        print("[Mock DE2] Conectado! Aguardando pacotes de janelas 3x3...")

        while True:
            header = recv_exact(sock, 15)
            mode, param, proc_w, proc_h, *kernel = struct.unpack("<BBHH9b", header)
            total_windows = proc_w * proc_h
            remaining = total_windows
            packets_read = 0
            raw_windows = bytearray()

            while remaining > 0:
                batch_wins = min(remaining, WINDOWS_PER_PACKET)
                batch = recv_exact(sock, batch_wins * WINDOW_BYTES)
                raw_windows.extend(batch)
                remaining -= batch_wins
                packets_read += 1

            # Simula o processamento do VHDL + escrita de 3 bits na BlockRAM
            wins = np.frombuffer(raw_windows, dtype=np.uint8).reshape((total_windows, 9))
            if mode == 0:
                out_8bit = np.where(wins[:, 4] > param, 255, 0).astype(np.int32)
            else:
                k = np.array(kernel, dtype=np.int32)
                acc = wins.astype(np.int32) @ k
                out_8bit = np.clip(np.abs(acc) >> (param & 0x0F), 0, 255)

            out_3bit = (out_8bit >> 5) & 0x07
            out_vga = ((out_3bit * 255) // 7).astype(np.uint8).reshape((proc_h, proc_w))
            cv2.imwrite(str(OUT_PATH), out_vga)

            mode_str = "Binarizacao" if mode == 0 else "Convolucao 3x3"
            print("\n--- Frame de janelas 3x3 recebido ---")
            print(f"  Modo             : {mode} ({mode_str})")
            if mode == 0:
                print(f"  Threshold        : {param}")
            else:
                print(f"  Shift            : {param}")
                print(f"  Kernel           : {kernel[:3]} / {kernel[3:6]} / {kernel[6:9]}")
            print(f"  Saida processada : {proc_w}x{proc_h} px")
            print(f"  Janelas 3x3      : {total_windows} ({total_windows * 9} bytes em {packets_read} pacotes)")
            print(f"  Imagem salva em  : {OUT_PATH}")

            sock.sendall(b"ok")


if __name__ == "__main__":
    main()
