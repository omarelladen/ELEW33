import base64
import os
import socket
import struct
import threading
import uuid
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Annotated

import cv2
import numpy as np
from numpy.lib.stride_tricks import sliding_window_view
import uvicorn
from fastapi import FastAPI, File, Form, HTTPException, Request, UploadFile
from fastapi.responses import HTMLResponse, RedirectResponse, Response
from fastapi.templating import Jinja2Templates


__version__ = "0.2.0"

# Configuracoes do servidor TCP (Nios II conecta aqui)
TCP_HOST = os.getenv("NIOS_HOST", "0.0.0.0")
TCP_PORT = int(os.getenv("NIOS_PORT", "8003"))
WEB_PORT = int(os.getenv("WEB_PORT", "8000"))

SEND_TIMEOUT = 30.0
ACK_TIMEOUT = 15.0
ACK_BUFFER_SIZE = 256

# Limite da BlockRAM M4K na Cyclone II: imagem processada de ate 330x330 (3 bits/pixel).
# Sem padding nas bordas, uma entrada W_in x H_in gera (W_in - 2) x (H_in - 2) janelas 3x3.
MAX_PROC_WIDTH = 330
MAX_PROC_HEIGHT = 330
MIN_IN_DIM = 3
MAX_IN_WIDTH = MAX_PROC_WIDTH + 2   # 332
MAX_IN_HEIGHT = MAX_PROC_HEIGHT + 2 # 332

# Empacotamento das janelas 3x3 p/ caber no buffer de 2000 bytes do Nios II (222 * 9 = 1998 B)
WINDOW_BYTES = 9
WINDOWS_PER_PACKET = 222
MAX_STORED_IMAGES = 10

BASE_DIR = Path(__file__).resolve().parent
templates = Jinja2Templates(directory=str(BASE_DIR / "templates"))

# Estado da conexao TCP com a placa DE2
conn_lock = threading.Lock()
nios_conn: socket.socket | None = None
nios_addr: tuple[str, int] | None = None

# Cache em memoria das imagens enviadas
image_store: dict[str, dict] = {}


def start_socket_server() -> None:
    """Escuta conexoes TCP vindas do Nios II na placa DE2."""
    global nios_conn, nios_addr

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((TCP_HOST, TCP_PORT))
    srv.listen(1)

    print(f"[TCP] Aguardando conexao da DE2 (Nios II) em {TCP_HOST}:{TCP_PORT} ...")

    while True:
        client_sock, addr = srv.accept()
        print(f"[TCP] DE2 conectada: {addr[0]}:{addr[1]}")
        with conn_lock:
            if nios_conn is not None:
                try:
                    nios_conn.close()
                except OSError:
                    pass
            nios_conn = client_sock
            nios_addr = addr


def get_nios_status() -> tuple[bool, str]:
    """Verifica se o socket TCP da DE2 continua ativo."""
    global nios_conn, nios_addr

    with conn_lock:
        if nios_conn is None:
            return False, f"Aguardando Nios II em {TCP_HOST}:{TCP_PORT}"

        try:
            data = nios_conn.recv(1, socket.MSG_PEEK | socket.MSG_DONTWAIT)
            if data == b"":
                nios_conn.close()
                nios_conn = None
                nios_addr = None
                return False, f"DE2 desconectou — aguardando reconexao em {TCP_HOST}:{TCP_PORT}"
        except (BlockingIOError, TimeoutError):
            pass
        except OSError:
            try:
                nios_conn.close()
            except OSError:
                pass
            nios_conn = None
            nios_addr = None
            return False, f"Aguardando Nios II em {TCP_HOST}:{TCP_PORT}"

        return True, f"DE2 conectada ({nios_addr[0]}:{nios_addr[1]})"


def extract_3x3_windows(img_gray: np.ndarray) -> tuple[np.ndarray, int, int]:
    """
    Fatia a imagem em tons de cinza (H_in x W_in) em todas as janelas 3x3 validas
    (sem padding), independente do modo (binarizacao ou convolucao).

    Retorna:
      - windows_flat: matriz uint8 de shape ((H_in - 2) * (W_in - 2), 9), onde cada
        linha contem [p00, p01, p02, p10, p11, p12, p20, p21, p22]
      - proc_w: largura da imagem processada (W_in - 2)
      - proc_h: altura da imagem processada (H_in - 2)
    """
    in_h, in_w = img_gray.shape
    if in_w < MIN_IN_DIM or in_h < MIN_IN_DIM:
        raise ValueError("A imagem de entrada deve ter pelo menos 3x3 pixels")

    windows_4d = sliding_window_view(img_gray, (3, 3))
    proc_h, proc_w = windows_4d.shape[0], windows_4d.shape[1]
    windows_flat = np.ascontiguousarray(windows_4d, dtype=np.uint8).reshape(-1, WINDOW_BYTES)
    return windows_flat, proc_w, proc_h


def build_window_packets(
    mode: int,
    threshold: int,
    shift: int,
    proc_w: int,
    proc_h: int,
    kernel: list[int],
    windows_flat: np.ndarray,
) -> tuple[bytes, list[bytes]]:
    """
    Monta o cabecalho de 15 bytes (com proc_w e proc_h da imagem processada) e quebra
    todas as janelas 3x3 (9 bytes cada) em pacotes de ate 222 janelas (1998 bytes).
    """
    param_byte = (threshold & 0xFF) if mode == 0 else (shift & 0x0F)
    header = struct.pack("<BBHH9b", mode, param_byte, proc_w, proc_h, *kernel)

    total_windows = windows_flat.shape[0]
    packets: list[bytes] = []
    for start in range(0, total_windows, WINDOWS_PER_PACKET):
        batch = windows_flat[start : start + WINDOWS_PER_PACKET]
        packets.append(batch.tobytes())

    return header, packets


def send_packets_to_nios(header: bytes, packets: list[bytes]) -> tuple[bool, str]:
    """Envia o cabecalho + pacotes de janelas 3x3 para a DE2 via TCP e aguarda ACK opcional."""
    global nios_conn, nios_addr

    total_bytes = len(header) + sum(len(p) for p in packets)
    num_packets = len(packets)

    with conn_lock:
        if nios_conn is None:
            return (
                False,
                f"Placa DE2 (Nios II) nao esta conectada na porta TCP {TCP_PORT}.",
            )

        # Limpa eventuais bytes antigos no buffer de recepcao
        try:
            while True:
                stale = nios_conn.recv(ACK_BUFFER_SIZE, socket.MSG_DONTWAIT)
                if stale == b"":
                    nios_conn.close()
                    nios_conn = None
                    nios_addr = None
                    return False, "Conexao encerrada pela DE2."
        except (BlockingIOError, TimeoutError):
            pass
        except OSError:
            try:
                nios_conn.close()
            except OSError:
                pass
            nios_conn = None
            nios_addr = None
            return False, "Conexao perdida com a DE2."

        try:
            nios_conn.settimeout(SEND_TIMEOUT)

            # 1) Envia o cabecalho de 15 bytes
            nios_conn.sendall(header)

            # 2) Envia cada pacote de janelas 3x3 (multiplos de 9 bytes, <= 1998 B)
            for pkt in packets:
                nios_conn.sendall(pkt)

            # 3) Aguarda confirmacao ("ok") enviada pela SendTask do Nios II
            try:
                nios_conn.settimeout(ACK_TIMEOUT)
                ack = nios_conn.recv(ACK_BUFFER_SIZE)
                if ack == b"":
                    nios_conn.close()
                    nios_conn = None
                    nios_addr = None
                    return False, "Conexao encerrada pela DE2 logo apos o envio."
                ack_txt = ack.decode("utf-8", errors="replace").strip()
                return (
                    True,
                    f"Enviado em {num_packets} pacotes ({total_bytes} B)! Resposta da DE2: {ack_txt}",
                )
            except socket.timeout:
                return (
                    True,
                    f"Enviado com sucesso em {num_packets} pacotes ({total_bytes} B)!",
                )
            finally:
                if nios_conn is not None:
                    try:
                        nios_conn.settimeout(None)
                    except OSError:
                        pass

        except socket.timeout:
            return False, "Timeout ao transmitir os pacotes de janelas para a DE2."
        except OSError as exc:
            try:
                nios_conn.close()
            except OSError:
                pass
            nios_conn = None
            nios_addr = None
            return False, f"Erro de socket com a DE2: {exc}"


def clamp_input_dimensions(width: int, height: int) -> tuple[int, int]:
    """Garante dimensoes de entrada entre 3x3 e 332x332 (saida ate 330x330 na BRAM)."""
    scale = min(MAX_IN_WIDTH / width, MAX_IN_HEIGHT / height, 1.0)
    new_w = max(MIN_IN_DIM, min(MAX_IN_WIDTH, int(round(width * scale))))
    new_h = max(MIN_IN_DIM, min(MAX_IN_HEIGHT, int(round(height * scale))))
    return new_w, new_h


def img_to_data_uri(img_gray: np.ndarray) -> str:
    """Converte matriz uint8 em data URI PNG p/ exibicao direta no HTML."""
    ok, png_buf = cv2.imencode(".png", img_gray)
    if not ok:
        raise RuntimeError("Falha ao codificar previa PNG")
    b64 = base64.b64encode(png_buf.tobytes()).decode("ascii")
    return f"data:image/png;base64,{b64}"


def simulate_hw_from_windows(
    windows_flat: np.ndarray,
    proc_w: int,
    proc_h: int,
    mode: int,
    threshold: int,
    shift: int,
    kernel: list[int],
) -> np.ndarray:
    """
    Simula exatamente o VHDL sobre as janelas 3x3 fatiadas (incluindo o truncamento
    de 8 bits para 3 bits gravados na BlockRAM do VGA).
    """
    if mode == 0:
        # Pixel central da janela 3x3 fica no indice 4 (p11)
        out_8bit = np.where(windows_flat[:, 4] > threshold, 255, 0).astype(np.int32)
    else:
        k = np.array(kernel, dtype=np.int32)
        acc = windows_flat.astype(np.int32) @ k
        out_8bit = np.clip(np.abs(acc) >> shift, 0, 255)

    # Truncamento para os 3 MSBs gravados na BlockRAM (bits 7..5)
    out_3bit = (out_8bit >> 5) & 0x07
    out_vga = ((out_3bit * 255) // 7).astype(np.uint8)
    return out_vga.reshape((proc_h, proc_w))


@asynccontextmanager
async def lifespan(app: FastAPI):
    threading.Thread(target=start_socket_server, daemon=True).start()
    yield


app = FastAPI(
    title="PDI DE2 Server",
    version=__version__,
    lifespan=lifespan,
)


@app.get("/favicon.ico", include_in_schema=False)
async def get_favicon():
    return Response(status_code=204)


@app.get("/", response_class=HTMLResponse)
@app.get("/index.html", response_class=HTMLResponse)
async def page_select_image(request: Request, error: str | None = None):
    connected, status_text = get_nios_status()
    return templates.TemplateResponse(
        request=request,
        name="index.html",
        context={
            "connected": connected,
            "status_text": status_text,
            "max_proc_w": MAX_PROC_WIDTH,
            "max_proc_h": MAX_PROC_HEIGHT,
            "max_in_w": MAX_IN_WIDTH,
            "max_in_h": MAX_IN_HEIGHT,
            "error": error,
        },
    )


@app.post("/upload")
async def upload_image(request: Request, image: Annotated[UploadFile, File()]):
    raw_bytes = await image.read()
    if not raw_bytes:
        return RedirectResponse(url="/?error=Arquivo+vazio", status_code=303)

    arr = np.frombuffer(raw_bytes, dtype=np.uint8)
    img_gray = cv2.imdecode(arr, cv2.IMREAD_GRAYSCALE)
    if img_gray is None:
        return RedirectResponse(
            url="/?error=Formato+de+imagem+invalido", status_code=303
        )

    orig_h, orig_w = img_gray.shape
    if orig_w < MIN_IN_DIM or orig_h < MIN_IN_DIM:
        return RedirectResponse(
            url="/?error=A+imagem+precisa+ter+pelo+menos+3x3+pixels", status_code=303
        )

    target_w, target_h = clamp_input_dimensions(orig_w, orig_h)

    if len(image_store) >= MAX_STORED_IMAGES:
        oldest_key = next(iter(image_store))
        image_store.pop(oldest_key, None)

    img_id = uuid.uuid4().hex[:12]
    image_store[img_id] = {
        "filename": image.filename or "imagem",
        "orig_w": orig_w,
        "orig_h": orig_h,
        "img_gray": img_gray,
        "default_w": target_w,
        "default_h": target_h,
    }

    return RedirectResponse(url=f"/config/{img_id}", status_code=303)


@app.get("/config/{img_id}", response_class=HTMLResponse)
async def page_config(request: Request, img_id: str):
    item = image_store.get(img_id)
    if item is None:
        return RedirectResponse(
            url="/?error=Sessao+da+imagem+expirou,+selecione+novamente",
            status_code=303,
        )

    in_w, in_h = item["default_w"], item["default_h"]
    proc_w, proc_h = in_w - 2, in_h - 2
    num_windows = proc_w * proc_h
    num_packets = (num_windows + WINDOWS_PER_PACKET - 1) // WINDOWS_PER_PACKET

    resized = (
        cv2.resize(item["img_gray"], (in_w, in_h), interpolation=cv2.INTER_AREA)
        if (in_w, in_h) != (item["orig_w"], item["orig_h"])
        else item["img_gray"]
    )

    connected, status_text = get_nios_status()
    return templates.TemplateResponse(
        request=request,
        name="config.html",
        context={
            "img_id": img_id,
            "filename": item["filename"],
            "orig_w": item["orig_w"],
            "orig_h": item["orig_h"],
            "width": in_w,
            "height": in_h,
            "proc_w": proc_w,
            "proc_h": proc_h,
            "min_in": MIN_IN_DIM,
            "max_in_w": MAX_IN_WIDTH,
            "max_in_h": MAX_IN_HEIGHT,
            "max_proc_w": MAX_PROC_WIDTH,
            "max_proc_h": MAX_PROC_HEIGHT,
            "wins_per_pkt": WINDOWS_PER_PACKET,
            "mode": 0,
            "threshold": 128,
            "shift": 0,
            "preset": "laplacian",
            "kernel": [0, 1, 0, 1, -4, 1, 0, 1, 0],
            "preview_src": img_to_data_uri(resized),
            "result_src": None,
            "connected": connected,
            "status_text": status_text,
            "send_ok": None,
            "send_msg": None,
            "header_hex": None,
            "num_windows": num_windows,
            "num_packets": num_packets,
            "payload_bytes": num_windows * WINDOW_BYTES,
        },
    )


@app.post("/process", response_class=HTMLResponse)
async def process_image(
    request: Request,
    img_id: Annotated[str, Form()],
    mode: Annotated[int, Form()],
    width: Annotated[int, Form()],
    height: Annotated[int, Form()],
    threshold: Annotated[int, Form()] = 128,
    shift: Annotated[int, Form()] = 0,
    preset: Annotated[str, Form()] = "custom",
    k0: Annotated[int, Form()] = 0,
    k1: Annotated[int, Form()] = 1,
    k2: Annotated[int, Form()] = 0,
    k3: Annotated[int, Form()] = 1,
    k4: Annotated[int, Form()] = -4,
    k5: Annotated[int, Form()] = 1,
    k6: Annotated[int, Form()] = 0,
    k7: Annotated[int, Form()] = 1,
    k8: Annotated[int, Form()] = 0,
):
    item = image_store.get(img_id)
    if item is None:
        return RedirectResponse(
            url="/?error=Sessao+da+imagem+expirou,+selecione+novamente",
            status_code=303,
        )

    if mode not in (0, 1):
        raise HTTPException(status_code=422, detail="Modo invalido (use 0 ou 1)")
    if not (MIN_IN_DIM <= width <= MAX_IN_WIDTH and MIN_IN_DIM <= height <= MAX_IN_HEIGHT):
        raise HTTPException(
            status_code=422,
            detail=f"Dimensoes de entrada devem estar entre {MIN_IN_DIM}x{MIN_IN_DIM} e {MAX_IN_WIDTH}x{MAX_IN_HEIGHT}",
        )
    if not (0 <= threshold <= 255):
        raise HTTPException(status_code=422, detail="Threshold deve ser 0..255")
    if not (0 <= shift <= 15):
        raise HTTPException(status_code=422, detail="Shift deve ser 0..15")

    kernel = [k0, k1, k2, k3, k4, k5, k6, k7, k8]
    if any(val < -128 or val > 127 for val in kernel):
        raise HTTPException(
            status_code=422,
            detail="Coeficientes do kernel devem ser int8 (-128 a 127)",
        )

    interp = (
        cv2.INTER_AREA
        if (width < item["orig_w"] or height < item["orig_h"])
        else cv2.INTER_LINEAR
    )
    img_resized = (
        cv2.resize(item["img_gray"], (width, height), interpolation=interp)
        if (width, height) != (item["orig_w"], item["orig_h"])
        else item["img_gray"]
    )

    # 1) Extrai no Python todas as janelas 3x3 (9 bytes cada) sem padding
    windows_flat, proc_w, proc_h = extract_3x3_windows(img_resized)

    # 2) Simula a saida esperada de 3 bits na BlockRAM p/ pre-visualizacao
    img_sim = simulate_hw_from_windows(
        windows_flat=windows_flat,
        proc_w=proc_w,
        proc_h=proc_h,
        mode=mode,
        threshold=threshold,
        shift=shift,
        kernel=kernel,
    )

    # 3) Quebra as janelas em pacotes TCP e envia para o Nios II
    header, packets = build_window_packets(
        mode=mode,
        threshold=threshold,
        shift=shift,
        proc_w=proc_w,
        proc_h=proc_h,
        kernel=kernel,
        windows_flat=windows_flat,
    )

    send_ok, send_msg = send_packets_to_nios(header, packets)
    connected, status_text = get_nios_status()

    num_windows = proc_w * proc_h
    return templates.TemplateResponse(
        request=request,
        name="config.html",
        context={
            "img_id": img_id,
            "filename": item["filename"],
            "orig_w": item["orig_w"],
            "orig_h": item["orig_h"],
            "width": width,
            "height": height,
            "proc_w": proc_w,
            "proc_h": proc_h,
            "min_in": MIN_IN_DIM,
            "max_in_w": MAX_IN_WIDTH,
            "max_in_h": MAX_IN_HEIGHT,
            "max_proc_w": MAX_PROC_WIDTH,
            "max_proc_h": MAX_PROC_HEIGHT,
            "wins_per_pkt": WINDOWS_PER_PACKET,
            "mode": mode,
            "threshold": threshold,
            "shift": shift,
            "preset": preset,
            "kernel": kernel,
            "preview_src": img_to_data_uri(img_resized),
            "result_src": img_to_data_uri(img_sim),
            "connected": connected,
            "status_text": status_text,
            "send_ok": send_ok,
            "send_msg": send_msg,
            "header_hex": header.hex(" ").upper(),
            "num_windows": num_windows,
            "num_packets": len(packets),
            "payload_bytes": num_windows * WINDOW_BYTES,
        },
    )


@app.get("/api/status")
async def api_status():
    connected, status_text = get_nios_status()
    return {"connected": connected, "status": status_text, "tcp_port": TCP_PORT}


if __name__ == "__main__":
    uvicorn.run(
        app="main:app",
        host="0.0.0.0",
        port=WEB_PORT,
        reload=False,
    )
