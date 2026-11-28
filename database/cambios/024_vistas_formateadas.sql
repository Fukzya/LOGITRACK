-- =====================================================================================
-- 024 - Vistas formateadas y comentadas (mismo SELECT)
-- =====================================================================================
-- QUÉ:
--   Se recrean las 9 vistas con EL MISMO SELECT que tenían (copiado de la base después del
--   023), pero escrito en varias líneas (una columna o un JOIN por línea) y con comentarios
--   "--" que explican qué es, por qué y dónde se usa cada una.
--
-- POR QUÉ:
--   Pedido del usuario (28/11/2026): las vistas eran difíciles de leer porque estaban en una
--   sola línea. Venían del volcado (mysqldump escribe cada vista en una línea).
--   MariaDB guarda dos textos de cada vista (archivo .frm de la vista):
--     - query=  el SELECT reescrito (nombres con comillas, logitrack. delante): es el que se
--               ejecuta y el que muestran SHOW CREATE VIEW, information_schema y mysqldump.
--     - source= el texto tal cual se escribió, con formato y comentarios. HeidiSQL muestra
--               este (lo lee del .frm), así que ahí se ve formateado.
--   El volcado (mysqldump) sigue trayendo las vistas en una línea: usa query=.
--
-- CÓMO SE CORRE (con --comments, si no el cliente mysql borra los comentarios):
--   Get-Content -Raw -Encoding UTF8 024_vistas_formateadas.sql | mysql --comments
--     --defaults-extra-file=... --default-character-set=utf8mb4 logitrack
--
-- CÓMO SE COMPROBÓ QUE NO CAMBIÓ LA LÓGICA:
--   Se comparó el query= (SELECT reescrito por MariaDB) de cada vista antes y después: iguales.
--
-- Orden: primero vista_sucursal_ubicacion (la usan casi todas) y vista_envios_pendientes antes
-- de vista_envios_sin_viaje. Los GRANT sobre las vistas no se pierden con CREATE OR REPLACE.
-- Re-ejecutable.
-- =====================================================================================


-- -------------------------------------------------------------------------------------
-- vista_sucursal_ubicacion (006)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_sucursal_ubicacion AS
-- QUÉ: cada sucursal con su localidad y provincia.
-- POR QUÉ: hay sucursales con el mismo nombre en provincias distintas; mostrarlas siempre con
--   la provincia evita confusiones. Es la base de casi todas las otras vistas.
-- DÓNDE: api/catalogos.php (todos los selects de sucursal), Sucursal.php, Viaje.php,
--   ViajeEnvio.php, procedimiento_buscar_rutas, procedimiento_resumen_por_sucursal.
SELECT
    s.sucursal_cod,
    s.sucursal_nombre,
    -- "Sucursal Puerto 46 (Mendoza)"
    CONCAT(s.sucursal_nombre, ' (', p.provincia_nombre, ')') AS sucursal_completa,
    s.direccion,
    l.localidad_cod,
    l.localidad_nombre,
    p.provincia_cod,
    p.provincia_nombre,
    s.activo
FROM sucursal s
JOIN localidad l ON l.localidad_cod = s.sucursal_localidad_cod
JOIN provincia p ON p.provincia_cod = l.provincia_cod;


-- -------------------------------------------------------------------------------------
-- vista_envios_detalle (014)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_envios_detalle AS
-- QUÉ: el envío con los nombres de todo (contenido, remitente, destinatario, sucursales,
--   dirección de entrega) en vez de los códigos.
-- POR QUÉ sin el último estado: con una función adentro + ORDER BY la base la calculaba para
--   las 8.000 filas (550 ms -> 110 ms sacándola). El estado lo agrega
--   Modelo::conNombreDeEstado solo para las 50 filas de la página.
-- DÓNDE: modelos/Envio.php (listado de Envíos, con Modelo::paginarPorClave).
SELECT
    e.nro_envio,
    e.fecha_envio,
    e.peso_kg,
    e.tipo_cont_cod,
    tc.tipo_cont_nombre,
    e.remitente_dni,
    CONCAT(rem.nombre, ' ', rem.apellido)       AS remitente_nombre,
    e.destinatario_dni,
    CONCAT(dest.nombre, ' ', dest.apellido)     AS destinatario_nombre,
    e.sucursal_orig_cod,
    so.sucursal_completa                        AS sucursal_orig_nombre,
    e.sucursal_dest_cod,
    sd.sucursal_completa                        AS sucursal_dest_nombre,
    e.direccion_entrega_id,
    CONCAT(d.calle_y_numero, ', ', l.localidad_nombre) AS direccion_entrega,
    e.activo
FROM envio e
JOIN tipo_contenido tc            ON tc.tipo_cont_cod  = e.tipo_cont_cod
-- cliente dos veces: una como remitente y otra como destinatario
JOIN cliente rem                  ON rem.cliente_dni   = e.remitente_dni
JOIN cliente dest                 ON dest.cliente_dni  = e.destinatario_dni
-- sucursal dos veces: origen y destino (con la provincia, desde la vista)
JOIN vista_sucursal_ubicacion so  ON so.sucursal_cod   = e.sucursal_orig_cod
JOIN vista_sucursal_ubicacion sd  ON sd.sucursal_cod   = e.sucursal_dest_cod
JOIN direccion d                  ON d.direccion_id    = e.direccion_entrega_id
JOIN localidad l                  ON l.localidad_cod   = d.localidad_cod;


-- -------------------------------------------------------------------------------------
-- vista_historial_completo (014)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_historial_completo AS
-- QUÉ: cada estado del historial con el nombre del estado, si es final y la sucursal completa.
-- DÓNDE: modelos/HistorialEstado.php (pantalla Historial y "Ver historial" de Envíos).
SELECT
    h.id_historial,
    h.nro_envio,
    h.sucursal_cod,
    s.sucursal_completa  AS sucursal_nombre,
    h.estado,
    est.estado_nombre,
    est.es_final,
    h.fecha_hora,
    h.observacion
FROM historial_estado h
JOIN estado_envio est            ON est.estado_cod = h.estado
JOIN vista_sucursal_ubicacion s  ON s.sucursal_cod = h.sucursal_cod;


-- -------------------------------------------------------------------------------------
-- vista_envios_pendientes (014)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_envios_pendientes AS
-- QUÉ: envíos activos cuyo ÚLTIMO estado no es final (no entregados ni devueltos), con dónde
--   están y cuántos días hace que no se mueven.
-- DÓNDE: menú principal, tarjeta "Envíos pendientes" (modelos/Tablero.php); base de
--   vista_envios_sin_viaje.
SELECT
    e.nro_envio,
    e.fecha_envio,
    e.peso_kg,
    CONCAT(rem.nombre, ' ', rem.apellido)    AS remitente,
    CONCAT(dest.nombre, ' ', dest.apellido)  AS destinatario,
    e.sucursal_orig_cod,
    so.sucursal_completa                     AS origen,
    e.sucursal_dest_cod,
    sd.sucursal_completa                     AS destino,
    h.estado                                 AS ultimo_estado_cod,
    est.estado_nombre                        AS ultimo_estado,
    h.sucursal_cod                           AS sucursal_actual_cod,
    sa.sucursal_completa                     AS sucursal_actual,
    h.fecha_hora                             AS fecha_ultimo_estado,
    TO_DAYS(CURDATE()) - TO_DAYS(h.fecha_hora) AS dias_sin_moverse
FROM envio e
-- El último estado: la subconsulta elige UNA fila del historial (la más nueva; si dos tienen
-- la misma hora, la de id mayor). Misma regla que funcion_ultimo_estado, sin llamarla: una
-- función por fila sería más lenta.
JOIN historial_estado h ON h.id_historial = (
        SELECT x.id_historial
        FROM historial_estado x
        WHERE x.nro_envio = e.nro_envio
        ORDER BY x.fecha_hora DESC, x.id_historial DESC
        LIMIT 1
    )
JOIN estado_envio est            ON est.estado_cod  = h.estado
JOIN cliente rem                 ON rem.cliente_dni = e.remitente_dni
JOIN cliente dest                ON dest.cliente_dni = e.destinatario_dni
JOIN vista_sucursal_ubicacion so ON so.sucursal_cod = e.sucursal_orig_cod
JOIN vista_sucursal_ubicacion sd ON sd.sucursal_cod = e.sucursal_dest_cod
-- sa = sucursal donde está ahora (la del último estado)
JOIN vista_sucursal_ubicacion sa ON sa.sucursal_cod = h.sucursal_cod
WHERE e.activo = 1          -- sin los dados de baja
  AND est.es_final = 0;     -- sin Entregado / Devuelto


-- -------------------------------------------------------------------------------------
-- vista_envios_sin_viaje (021)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_envios_sin_viaje AS
-- QUÉ: los envíos pendientes que todavía no tienen ninguna fila en viaje_envio (ningún viaje
--   los lleva). Se apoya en vista_envios_pendientes (vista sobre vista).
-- DÓNDE: tarjeta del menú "N sin viaje asignado", filtro "Sin viaje" y botón "Asignar viaje"
--   de Envíos (Envio.php), y el asistente en modo asignar (Envio::bloquearSinViaje).
SELECT
    p.nro_envio,
    p.fecha_envio,
    p.peso_kg,
    p.remitente,
    p.destinatario,
    p.sucursal_orig_cod,
    p.origen,
    p.sucursal_dest_cod,
    p.destino,
    p.ultimo_estado_cod,
    p.ultimo_estado,
    p.sucursal_actual_cod,
    p.sucursal_actual,
    p.fecha_ultimo_estado,
    p.dias_sin_moverse
FROM vista_envios_pendientes p
WHERE NOT EXISTS (          -- NOT EXISTS: basta con encontrar una asignación para descartarlo
    SELECT 1
    FROM viaje_envio ve
    WHERE ve.nro_envio = p.nro_envio
    LIMIT 1
);


-- -------------------------------------------------------------------------------------
-- vista_viajes_en_curso (014, reemplazó a vista_viajes_activos)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_viajes_en_curso AS
-- QUÉ: viajes que ya salieron y no tienen llegada, con carga, cantidad de envíos y horas de
--   atraso respecto de la llegada estimada.
-- DÓNDE: tarjeta "Viajes en curso" del menú (Tablero.php) y filtro "Solo en curso" de
--   Viajes (Viaje.php).
SELECT
    v.viaje_id,
    v.fecha_salida,
    v.llegada_estimada,                      -- columna virtual: salida + 24 h
    v.sucursal_origen_cod,
    so.sucursal_completa                     AS origen,
    v.sucursal_destino_cod,
    sd.sucursal_completa                     AS destino,
    v.vehiculo_patente,
    CONCAT(ve.marca, ' ', ve.modelo)         AS vehiculo,
    v.chofer_legajo,
    CONCAT(c.nombre, ' ', c.apellido)        AS chofer_nombre,
    tv.tipo_veh_capacidad_kg                 AS capacidad,
    funcion_carga_viaje(v.viaje_id)          AS carga,      -- kg que lleva (sin bloquear)
    (SELECT COUNT(*)
       FROM viaje_envio x
      WHERE x.viaje_id = v.viaje_id)         AS cantidad_envios,
    -- 0 si todavía está en horario; si no, horas desde la llegada estimada
    GREATEST(0, TIMESTAMPDIFF(HOUR, v.llegada_estimada, NOW())) AS horas_atraso
FROM viaje v
JOIN vehiculo ve                 ON ve.vehiculo_patente = v.vehiculo_patente
JOIN tipo_vehiculo tv            ON tv.tipo_veh_cod     = ve.tipo_veh_cod
JOIN chofer c                    ON c.chofer_legajo     = v.chofer_legajo
JOIN vista_sucursal_ubicacion so ON so.sucursal_cod     = v.sucursal_origen_cod
JOIN vista_sucursal_ubicacion sd ON sd.sucursal_cod     = v.sucursal_destino_cod
WHERE v.fecha_llegada IS NULL       -- no llegó (no se cerró)
  AND v.fecha_salida <= NOW();      -- y ya salió


-- -------------------------------------------------------------------------------------
-- vista_viajes_programados (007/012)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=TEMPTABLE DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_viajes_programados AS
-- QUÉ: viajes que todavía no salieron, con provincia de origen/destino, carga y kg libres.
-- POR QUÉ ALGORITHM=TEMPTABLE: procedimiento_buscar_rutas la cruza consigo misma (trasbordos);
--   con MERGE la función de carga se recalculaba por cada combinación (1,6 s); con TEMPTABLE
--   la vista se calcula una vez (una fila por viaje) y después se cruza (0,13 s).
-- DÓNDE: procedimiento_buscar_rutas (asistente), tarjeta "Viajes programados" (Tablero.php),
--   Viaje.php.
SELECT
    v.viaje_id,
    v.fecha_salida,
    v.llegada_estimada,
    v.sucursal_origen_cod,
    so.sucursal_completa                     AS origen,
    so.provincia_cod                         AS origen_provincia,
    v.sucursal_destino_cod,
    sd.sucursal_completa                     AS destino,
    sd.provincia_cod                         AS destino_provincia,
    v.vehiculo_patente,
    CONCAT(ve.marca, ' ', ve.modelo)         AS vehiculo,
    tv.tipo_veh_nombre,
    CONCAT(c.nombre, ' ', c.apellido)        AS chofer_nombre,
    tv.tipo_veh_capacidad_kg                 AS capacidad,
    funcion_carga_viaje(v.viaje_id)          AS carga,
    tv.tipo_veh_capacidad_kg
      - funcion_carga_viaje(v.viaje_id)      AS libre,      -- lo usa buscar_rutas: libre >= peso
    (SELECT COUNT(*)
       FROM viaje_envio x
      WHERE x.viaje_id = v.viaje_id)         AS cantidad_envios
FROM viaje v
JOIN vehiculo ve                 ON ve.vehiculo_patente = v.vehiculo_patente
JOIN tipo_vehiculo tv            ON tv.tipo_veh_cod     = ve.tipo_veh_cod
JOIN chofer c                    ON c.chofer_legajo     = v.chofer_legajo
JOIN vista_sucursal_ubicacion so ON so.sucursal_cod     = v.sucursal_origen_cod
JOIN vista_sucursal_ubicacion sd ON sd.sucursal_cod     = v.sucursal_destino_cod
WHERE v.fecha_llegada IS NULL
  AND v.fecha_salida > NOW();       -- todavía no salió


-- -------------------------------------------------------------------------------------
-- vista_clientes_con_envios (014)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_clientes_con_envios AS
-- QUÉ: cada cliente con su localidad/provincia y cuántos envíos mandó, recibió y en total.
-- POR QUÉ subconsultas y no GROUP BY con dos JOIN: más rápido (0,5 s -> 0,1 s) y sin contar
--   de más (dos JOIN a envio multiplican las filas: 3 mandados x 2 recibidos = 6).
-- DÓNDE: tarjeta de clientes del menú principal (Tablero.php).
SELECT
    c.cliente_dni,
    CONCAT(c.nombre, ' ', c.apellido)  AS nombre_completo,
    c.mail,
    c.telefono,
    l.localidad_nombre,
    p.provincia_nombre,
    c.activo,
    (SELECT COUNT(*) FROM envio e WHERE e.remitente_dni    = c.cliente_dni) AS cantidad_envios_como_remitente,
    (SELECT COUNT(*) FROM envio e WHERE e.destinatario_dni = c.cliente_dni) AS cantidad_envios_como_destinatario,
    (SELECT COUNT(*) FROM envio e WHERE e.remitente_dni    = c.cliente_dni)
  + (SELECT COUNT(*) FROM envio e WHERE e.destinatario_dni = c.cliente_dni) AS total_envios
FROM cliente c
JOIN localidad l ON l.localidad_cod = c.localidad_cod
JOIN provincia p ON p.provincia_cod = l.provincia_cod;


-- -------------------------------------------------------------------------------------
-- vista_sesiones_abiertas (011)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_sesiones_abiertas AS
-- QUÉ: sesiones sin cerrar y usadas en los últimos funcion_minutos_sesion() minutos (30), con
--   usuario, rol, minutos conectado y sin uso.
-- DÓNDE: pantalla Sesiones del admin (api/sesiones.php, Sesion.php).
SELECT
    s.sesion_id,
    s.usuario_id,
    u.username,
    u.rol,
    s.inicio,
    s.ultimo_acceso,
    TIMESTAMPDIFF(MINUTE, s.inicio, NOW())        AS minutos_conectado,
    TIMESTAMPDIFF(MINUTE, s.ultimo_acceso, NOW()) AS minutos_sin_uso,
    s.ip,
    s.navegador,
    s.token_hash
FROM sesion s
JOIN usuario u ON u.usuario_id = s.usuario_id
WHERE s.fin IS NULL                                                     -- no se cerró
  AND s.ultimo_acceso >= NOW() - INTERVAL funcion_minutos_sesion() MINUTE;  -- y no venció
