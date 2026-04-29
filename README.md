# WiFlux

WiFlux es una app de escritorio (Wails + Go + Vue) para transferir archivos por WiFi usando un protocolo TCP con validación de integridad por hash SHA-256.

Este README explica:
- Qué envía y qué recibe la app.
- Cómo funciona el protocolo (metadatos, chunks, progreso, verificación).
- Qué debes implementar en Flutter para integrarte correctamente.
- Reglas de guardado (selección de carpeta antes de recibir).

## Resumen rápido

- El envío se hace por TCP al `host:port` del receptor.
- El receptor escucha por defecto en el puerto `5050`.
- Cada archivo se envía con:
	1) metadatos (`transfer_request`),
	2) chunks (`chunk`),
	3) cierre (`transfer_complete`),
	4) validación final (`transfer_verified`).
- El receptor valida hash SHA-256 antes de marcar éxito.
- Si no hay carpeta destino seleccionada, el receptor rechaza la transferencia.

## Conexión de red

- Dirección local sugerida: método Go `GetOutboundIP()`.
- Listener receptor Go:
	- `StartReceiver(port)` inicia escucha TCP.
	- `StopReceiver()` detiene escucha.
	- `ReceiverStatus()` devuelve estado y dirección activa.
- En UI, cuando envías, se conecta a la IP/puerto que ingresas en el formulario.

## Protocolo de transporte

Cada mensaje viaja como **una línea JSON** (newline-delimited JSON).

Estructura de sobre:

```json
{
	"type": "transfer_request | transfer_response | chunk | transfer_complete | transfer_verified",
	"payload": { "...": "..." }
}
```

## Tipos de mensaje

### 1) `transfer_request` (emisor -> receptor)

Metadatos del archivo a transferir:

```json
{
	"transferId": "uuid-o-id-hex",
	"fileName": "foto.jpg",
	"originalExtension": ".jpg",
	"mimeType": "image/jpeg",
	"size": 2483921,
	"sha256": "abc123...",
	"lastModified": "2026-04-26T17:20:00Z",
	"saveAsSuggestedName": "foto.jpg"
}
```

### 2) `transfer_response` (receptor -> emisor)

Respuesta de aceptación:

```json
{
	"accepted": true,
	"reason": ""
}
```

Si `accepted` es `false`, `reason` describe por qué se rechazó.

### 3) `chunk` (emisor -> receptor)

Datos binarios codificados en base64:

```json
{
	"transferId": "...",
	"index": 0,
	"dataBase64": "..."
}
```

- Tamaño de chunk actual en Go: `64 KB` antes de base64.

### 4) `transfer_complete` (emisor -> receptor)

Marca fin del archivo:

```json
{
	"transferId": "...",
	"sha256": "abc123..."
}
```

### 5) `transfer_verified` (receptor -> emisor)

Confirmación final:

```json
{
	"ok": true,
	"sha256": "abc123...",
	"message": ""
}
```

Si `ok` es `false`, el archivo se considera fallido.

## Flujo completo recomendado

1. Emisor abre conexión TCP a `receiverIP:receiverPort`.
2. Emisor envía `transfer_request`.
3. Receptor valida condiciones y responde `transfer_response`.
4. Si acepta, emisor envía `chunk` en secuencia.
5. Emisor envía `transfer_complete`.
6. Receptor recalcula hash del archivo recibido.
7. Receptor responde `transfer_verified`.
8. Emisor marca éxito solo si `ok = true`.

## Selección de carpeta antes de guardar

Regla importante de esta app:

- El receptor **no debe guardar** si no hay carpeta destino seleccionada.
- Si no hay carpeta, debe rechazar con:
	- `accepted: false`
	- `reason: "selecciona carpeta destino"`

Comportamiento actual en Go:
- Los archivos entrantes se escriben temporalmente como `*.part`.
- Si el hash coincide, se renombran al nombre final.
- Si falla, se limpia el temporal.
- Si ya existe un nombre, se genera uno único: `archivo (1).ext`, `archivo (2).ext`, etc.

## Progreso

El backend emite eventos de estado y progreso:

- `transfer:progress`
	- `fileName`
	- `sentBytes`
	- `totalBytes`
	- `percent`

- `transfer:status`
	- `stage` (`sending`, `receiving`, `done`, `error`, `receiver`, `received`)
	- `message`

La UI consume estos eventos para barra de progreso y mensajes.

## Qué implementar en Flutter

Si Flutter será el receptor:

1. Levantar servidor TCP (`ServerSocket.bind(ip, port)`).
2. Parsear stream como líneas JSON (`\n`).
3. Implementar los 5 tipos de mensajes del protocolo.
4. Solicitar al usuario carpeta destino antes de aceptar.
5. Al recibir `transfer_request`, responder `transfer_response`.
6. Escribir `chunk` decodificando base64.
7. Mantener hash incremental SHA-256 en paralelo.
8. Al `transfer_complete`, comparar hash y responder `transfer_verified`.
9. Reportar progreso con `receivedBytes / size`.
10. Manejar errores de red y limpieza de archivos parciales.

Si Flutter será el emisor, invertir el flujo usando exactamente los mismos mensajes.

## Contrato mínimo para interoperabilidad

Para que Go y Flutter se entiendan sin errores:

- UTF-8 para strings.
- Tamaños en bytes exactos (`size`, `sentBytes`, `totalBytes`).
- `transferId` consistente en todos los mensajes de ese archivo.
- `sha256` en hex minúscula.
- Mensajes delimitados por salto de línea.

## Ejecución del proyecto (Bun + Go)

- Frontend build:
	- `cd frontend`
	- `bun install`
	- `bun run build`

- Backend build:
	- `go build ./...`