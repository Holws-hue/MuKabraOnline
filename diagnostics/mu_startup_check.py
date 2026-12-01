"""Exercise the production channel bootstrap without credentials."""
import os
import socket
import struct

from louis31_probe import read_c_frame, recv_exact


def main():
    host = os.environ["KABRA_CONNECT_HOST"]
    port = int(os.environ["KABRA_CONNECT_PORT"])
    with socket.create_connection((host, port), timeout=6) as connection:
        hello = read_c_frame(connection)
        if hello[2:4] != b"\x00\x01":
            raise ValueError("Saludo inesperado del ConnectServer")
        connection.sendall(bytes.fromhex("C1 04 F4 06"))
        servers = read_c_frame(connection)
        offset = 3 if servers[0] == 0xC2 else 2
        if servers[offset:offset + 2] != b"\xF4\x06":
            raise ValueError("Respuesta inesperada al consultar canales")
        print("ConnectServer: saludo y lista de canales OK", flush=True)
        connection.sendall(bytes.fromhex("C1 06 F4 03 09 00"))
        address = read_c_frame(connection)
        if len(address) < 22 or address[2:4] != b"\xF4\x03":
            raise ValueError("KABRA PVP no devolvió un destino")
        game_host = address[4:20].split(b"\0", 1)[0].decode("ascii")
        game_port = struct.unpack_from("<H", address, 20)[0]
    with socket.create_connection((game_host, game_port), timeout=6) as connection:
        header = recv_exact(connection, 1)[0]
        if header not in (0xD0, 0xC1):
            raise ValueError("El canal PVP devolvió un saludo desconocido")
    print("KABRA PVP: conexión y saludo inicial OK", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, EOFError) as exc:
        raise SystemExit(f"No completó el arranque online: {type(exc).__name__}") from None
