-- =====================================================================================
-- 026 - Interacciones entre objetos de la base, anotadas en comentarios (mismo código)
-- =====================================================================================
-- QUÉ:
--   Se recrean las 7 funciones, los 13 procedimientos, los 19 triggers y las 9 vistas con EL
--   MISMO CÓDIGO (el del 023 y el 024) y se agregan comentarios con etiquetas fijas:
--     -- >> USA x: ...         justo antes de la primera llamada a la función, procedimiento o
--                              vista x.
--     -- >> DISPARA en t (EV): justo antes del primer INSERT / UPDATE / DELETE sobre la tabla t
--                              que tiene triggers para ese evento (escribir en t los dispara).
--     -- << LA USAN: ...       arriba de todo, en los objetos que no usan a ningún otro: quién
--                              los usa (otras rutinas, triggers, vistas o archivos PHP).
--     -- << LO DISPARAN: ...   ídem para los triggers: quién escribe en su tabla.
--   Para ver todas las relaciones: buscar ">> USA", ">> DISPARA" o "<< LA USAN".
--
-- POR QUÉ:
--   Pedido del usuario (28/11/2026): entender las interacciones entre los objetos de la base
--   leyendo el código de cada uno. Se pidió en color violeta (comentario condicional /*! */),
--   pero MariaDB no los guarda: "/*! texto */" se ejecuta como código (error 1064) y
--   "/*!99999 texto */" se borra al guardar la rutina (probado). Los comentarios "--" sí quedan.
--
-- CÓMO SE GENERÓ: las etiquetas se calcularon leyendo el código (sin comentarios ni textos
--   entre comillas) y los archivos PHP del proyecto; no se escribieron a mano.
--
-- CÓMO SE CORRE (con --comments, si no el cliente mysql borra los comentarios):
--   Get-Content -Raw -Encoding UTF8 026_interacciones_en_comentarios.sql | mysql
--     --defaults-extra-file=... --comments --default-character-set=utf8mb4 logitrack
--
-- CÓMO SE COMPROBÓ QUE NO CAMBIÓ LA LÓGICA: volcado de rutinas y triggers antes y después, sin
--   comentarios ni espacios: iguales. Vistas: el SELECT reescrito (query=) igual.
--   Se vuelven a dar los 14 GRANT EXECUTE (recrear una rutina borra sus permisos).
-- Re-ejecutable: CREATE OR REPLACE.
-- =====================================================================================

-- Mismo sql_mode con el que estaban creadas (cada rutina/trigger guarda el suyo).
SET SESSION sql_mode = 'NO_ZERO_IN_DATE,NO_ZERO_DATE,NO_ENGINE_SUBSTITUTION';

DELIMITER $$

-- =====================================================================================
-- FUNCIONES (devuelven UN valor; se pueden usar dentro de SELECT, WHERE, vistas y triggers)
-- =====================================================================================

CREATE OR REPLACE DEFINER=`root`@`localhost` FUNCTION funcion_carga_viaje(p_viaje_id INT) RETURNS decimal(10,2)
    READS SQL DATA
    COMMENT 'Kg que lleva un viaje (suma del peso de sus envíos), SIN bloquear. Para mostrar: vista_viajes_en_curso, vista_viajes_programados, Viaje.php (listado, detalle).'
BEGIN
    -- << LA USAN: vista_viajes_en_curso, vista_viajes_programados, modelos/Viaje.php
    -- QUÉ: suma el peso de todos los envíos asignados al viaje (viaje_envio + envio).
    -- POR QUÉ una función: la misma cuenta se necesita en vistas, listados y detalle; así la
    --   fórmula está en un solo lugar.
    -- DÓNDE: vista_viajes_en_curso y vista_viajes_programados (columnas carga / libre),
    --   modelos/Viaje.php (listado y detalle), paginas/viajes/detalle.php.
    -- OJO: lectura normal (sin bloqueo). Para CONTROLAR la capacidad se usa
    --   funcion_carga_viaje_bloqueando (ver más abajo).
    DECLARE v_carga DECIMAL(10,2);
    -- COALESCE: un viaje sin envíos da 0 y no NULL.
    SELECT COALESCE(SUM(e.peso_kg), 0) INTO v_carga
      FROM viaje_envio x JOIN envio e ON e.nro_envio = x.nro_envio
     WHERE x.viaje_id = p_viaje_id;
    RETURN v_carga;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` FUNCTION funcion_carga_viaje_bloqueando(p_viaje_id INT) RETURNS decimal(10,2)
    READS SQL DATA
    COMMENT 'Kg cargados en el viaje, leídos CON bloqueo (último dato confirmado). Para controles de capacidad en triggers, no para listados.'
BEGIN
    -- << LA USAN: trigger_before_update_envio, trigger_before_update_viaje,
    --      trigger_before_insert_viaje_envio
    -- QUÉ: la misma suma que funcion_carga_viaje, pero leyendo con LOCK IN SHARE MODE.
    -- POR QUÉ (cambio 017, concurrencia): en REPEATABLE READ una lectura normal ve la "foto"
    --   sacada al principio de la transacción. Dos asignaciones al mismo tiempo veían la moto
    --   vacía y la cargaban con 60 kg teniendo 50 kg de capacidad. La lectura con bloqueo lee el
    --   último dato confirmado y frena a quien quiera cambiar esas filas hasta el COMMIT.
    -- DÓNDE: trigger_before_insert_viaje_envio (asignar), trigger_before_update_viaje (cambiar
    --   el vehículo) y trigger_before_update_envio (subir el peso de un envío).
    DECLARE v_carga DECIMAL(10,2);
    SELECT COALESCE(SUM(e.peso_kg), 0) INTO v_carga
      FROM viaje_envio x JOIN envio e ON e.nro_envio = x.nro_envio
     WHERE x.viaje_id = p_viaje_id
      LOCK IN SHARE MODE;
    RETURN v_carga;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` FUNCTION funcion_ultimo_estado(p_nro_envio INT) RETURNS varchar(30) CHARSET utf8mb4 COLLATE utf8mb4_spanish_ci
    READS SQL DATA
    COMMENT 'Código del estado actual de un envío (el último del historial). Usada por funcion_envio_terminado, trigger de viaje_envio, Modelo::conNombreDeEstado y Viaje.php.'
BEGIN
    -- << LA USAN: funcion_envio_terminado, trigger_before_insert_viaje_envio, modelos/Modelo.php,
    --      modelos/Viaje.php
    -- QUÉ: devuelve el estado más reciente del envío (p. ej. 'EN_TRANSITO'); NULL si no tiene.
    -- POR QUÉ: el estado NO se guarda en envio (sería un dato repetido que puede quedar
    --   desactualizado, 3FN): se calcula siempre desde historial_estado.
    -- DÓNDE: funcion_envio_terminado, trigger_before_insert_viaje_envio, modelos/Modelo.php
    --   (conNombreDeEstado: columna "Último estado" de Envíos, solo para la página que se ve) y
    --   modelos/Viaje.php (envíos del detalle de un viaje).
    DECLARE v_estado VARCHAR(30) DEFAULT NULL;
    -- Orden por fecha y, si hay dos en el mismo segundo, por id (el que se cargó después).
    -- Usa el índice (nro_envio, fecha_hora, id_historial) del cambio 015.
    SELECT estado INTO v_estado
      FROM historial_estado
     WHERE nro_envio = p_nro_envio
     ORDER BY fecha_hora DESC, id_historial DESC
     LIMIT 1;
    RETURN v_estado;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` FUNCTION funcion_envio_terminado(p_nro_envio INT) RETURNS tinyint(4)
    READS SQL DATA
    COMMENT '1 si el envío ya terminó (último estado final: Entregado o Devuelto), 0 si sigue pendiente. Usada en cerrar_viaje, resumen_por_sucursal, filtro "Solo pendientes" y Viaje.php.'
BEGIN
    -- QUÉ: 1 = el envío está en un estado final (estado_envio.es_final = 1), 0 = pendiente.
    -- POR QUÉ: "¿ya terminó?" se pregunta en muchos lugares; con la función la regla (qué
    --   estados son finales) sale del catálogo y no de una lista escrita en el código.
    -- DÓNDE: procedimiento_cerrar_viaje (solo pasa a "En sucursal" lo no terminado),
    --   procedimiento_resumen_por_sucursal (pendientes_hoy), modelos/Envio.php (filtro "Solo
    --   pendientes") y modelos/Viaje.php ("Agregar envíos pendientes" del detalle).
    DECLARE v_estado VARCHAR(30);
    DECLARE v_final TINYINT DEFAULT 0;
    -- Paso 1: estado actual (reutiliza la otra función: la regla del "último" está en un lugar).
    -- >> USA funcion_ultimo_estado: código del último estado del envío
    SET v_estado = funcion_ultimo_estado(p_nro_envio);
    -- Paso 2: el catálogo dice si ese estado es final.
    SELECT es_final INTO v_final FROM estado_envio WHERE estado_cod = v_estado;
    RETURN v_final;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` FUNCTION funcion_licencia_maneja_especial(p_licencia VARCHAR(5)) RETURNS tinyint(4)
    DETERMINISTIC
    COMMENT '1 si la licencia habilita a manejar vehículos con licencia especial (camión, semirremolque). Único lugar con la regla C/E: procedimiento_validar_recursos_viaje y Viaje::recursosLibres.'
BEGIN
    -- << LA USAN: procedimiento_validar_recursos_viaje, modelos/Viaje.php
    -- QUÉ: 1 si la licencia es C o E (las que habilitan camión y semirremolque).
    -- POR QUÉ (cambio 020, "reglas en un solo lugar"): antes la lista C/E estaba repetida en
    --   PHP y en la base. Ahora está SOLO acá; el PHP pregunta a la base.
    -- DÓNDE: procedimiento_validar_recursos_viaje (regla) y modelos/Viaje.php recursosLibres
    --   (devuelve habilitado_especial para que el asistente muestre solo choferes válidos).
    -- DETERMINISTIC: mismo dato de entrada, mismo resultado (no lee tablas).
    RETURN p_licencia IN ('C', 'E');
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` FUNCTION funcion_minutos_sesion() RETURNS int(11)
    NO SQL
    DETERMINISTIC
    COMMENT 'Minutos sin uso hasta que vence una sesión (30). Usada por funcion_sesion_activa, cerrar_sesiones_vencidas y vista_sesiones_abiertas.'
BEGIN
    -- << LA USAN: funcion_sesion_activa, procedimiento_cerrar_sesiones_vencidas,
    --      vista_sesiones_abiertas
    -- QUÉ: el tiempo de inactividad de la sesión, en un solo lugar de la base.
    -- POR QUÉ: las dos rutinas y la vista de sesiones usan el mismo número; si mañana se quiere
    --   15 minutos se cambia solo acá.
    -- OJO: config/session.php tiene la constante MINUTOS_SESION (para la cookie): tiene que
    --   ser el mismo número.
    RETURN 30;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` FUNCTION funcion_sesion_activa(p_sesion_id INT) RETURNS tinyint(1)
    READS SQL DATA
    COMMENT '1 si la sesión sigue abierta y se usó en los últimos funcion_minutos_sesion() minutos. La consulta config/session.php (Sesion.php) en cada pedido.'
BEGIN
    -- QUÉ: 1 = la sesión sirve, 0 = cerrada, vencida o inexistente.
    -- POR QUÉ (cambio 011): la BASE decide si una sesión vale, no solo PHP. Así una baja de
    --   usuario o un cambio de rol (trigger_after_update_usuario) corta la sesión al instante.
    -- DÓNDE: modelos/Sesion.php, llamado desde verificar_sesion() de config/session.php en
    --   cada pedido a la API y en cada pantalla.
    DECLARE v_activa TINYINT(1) DEFAULT 0;
    -- Abierta (sin fin) y con uso reciente.
    -- >> USA funcion_minutos_sesion: minutos sin uso hasta que vence una sesión (30)
    SELECT (fin IS NULL AND ultimo_acceso >= NOW() - INTERVAL funcion_minutos_sesion() MINUTE)
      INTO v_activa
      FROM sesion WHERE sesion_id = p_sesion_id;
    -- Si la sesión no existe el SELECT no trae fila: COALESCE devuelve 0.
    RETURN COALESCE(v_activa, 0);
END$$

-- =====================================================================================
-- PROCEDIMIENTOS (hacen una tarea completa; se llaman con CALL)
-- =====================================================================================

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_auditar(
    IN p_tabla VARCHAR(30), IN p_clave VARCHAR(30), IN p_operacion VARCHAR(10),
    IN p_campo VARCHAR(40), IN p_anterior VARCHAR(255), IN p_nuevo VARCHAR(255)
)
    COMMENT 'Escribe UNA fila en auditoria (tabla, clave, operación, campo, antes, después, usuario) solo si el valor cambió. Lo llaman los triggers AFTER de envio, viaje y usuario.'
BEGIN
    -- << LA USAN: trigger_after_insert_envio, trigger_after_update_envio,
    --      trigger_after_insert_usuario, trigger_after_update_usuario, trigger_after_insert_viaje,
    --      trigger_after_update_viaje, trigger_after_delete_viaje
    -- QUÉ: registra un cambio en la tabla auditoria.
    -- POR QUÉ (cambio 013): los triggers de auditoría llaman una vez por columna; con el
    --   procedimiento la regla "solo si cambió" y el "quién" están en un solo lugar.
    -- DÓNDE: trigger_after_insert/update_envio, trigger_after_insert/update/delete_viaje,
    --   trigger_after_insert/update_usuario. Se ve en paginas/auditoria y "Ver cambios".
    -- Se guarda si es un DELETE o si el valor cambió. <=> compara también NULL con NULL.
    IF p_operacion = 'DELETE' OR NOT (p_anterior <=> p_nuevo) THEN
        -- Usuario: @usuario_app lo pone la app al conectarse (el usuario de LogiTrack que
        -- está logueado); si el cambio viene de afuera (HeidiSQL, un script) queda la cuenta
        -- de la base (CURRENT_USER()).
        INSERT INTO auditoria (tabla, clave, operacion, campo, valor_anterior, valor_nuevo, usuario)
        VALUES (p_tabla, p_clave, p_operacion, p_campo, p_anterior, p_nuevo,
                COALESCE(@usuario_app, CURRENT_USER()));
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_crear_envio(
    IN fecha_del_envio        DATE,
    IN peso_del_envio         DECIMAL(8,2),
    IN codigo_tipo_contenido  CHAR(3),
    IN dni_remitente          INT,
    IN dni_destinatario       INT,
    IN codigo_sucursal_origen VARCHAR(10),
    IN codigo_sucursal_destino VARCHAR(10),
    IN id_direccion_entrega   INT
)
    COMMENT 'Da de alta un envío y devuelve su número (nro_envio_creado). Único camino de alta: Envio::crear (Envíos y asistente Nuevo envío) y datos_de_hoy.php.'
BEGIN
    -- QUÉ: inserta el envío. Las reglas las controla la base sola al insertar:
    --   trigger_before_insert_envio (fecha no futura, dirección del destinatario), CHECK de
    --   peso, FK de clientes/sucursales; y trigger_after_insert_envio crea el estado RECIBIDO.
    -- POR QUÉ (cambio 016, seguridad): la cuenta de la app NO tiene INSERT sobre envio; solo
    --   EXECUTE de este procedimiento. Así no hay otro camino para crear envíos.
    -- DÓNDE: modelos/Envio.php (alta desde paginas/envios y paso 4 del asistente
    --   paginas/nuevo_envio, dentro de su transacción) y database/pruebas/datos_de_hoy.php.
    -- >> DISPARA en envio (INSERT): trigger_before_insert_envio (fecha no futura y dirección del destinatario),
    --      trigger_after_insert_envio (crea el estado RECIBIDO y audita el alta)
    INSERT INTO envio (
        fecha_envio, peso_kg, tipo_cont_cod,
        remitente_dni, destinatario_dni,
        sucursal_orig_cod, sucursal_dest_cod,
        direccion_entrega_id
    ) VALUES (
        fecha_del_envio, peso_del_envio, codigo_tipo_contenido,
        dni_remitente, dni_destinatario,
        codigo_sucursal_origen, codigo_sucursal_destino,
        id_direccion_entrega
    );

    -- Devuelve el número generado (AUTO_INCREMENT) para que la app lo muestre o lo asigne.
    SELECT LAST_INSERT_ID() AS nro_envio_creado;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_registrar_estado_envio(
    IN  p_nro_envio    INT,
    IN  p_sucursal_cod VARCHAR(10),
    IN  p_estado       VARCHAR(30),
    IN  p_fecha_hora   DATETIME,
    IN  p_observacion  TEXT,
    OUT p_id_historial INT
)
    COMMENT 'Registra un estado nuevo de un envío (con mensajes claros) y devuelve el id por OUT. Usado por "Cambiar estado" (Envíos) e Historial (HistorialEstado.php) y datos_de_hoy.php.'
BEGIN
    -- QUÉ: agrega una fila al historial de estados.
    -- POR QUÉ: el historial es inmutable (no hay UPDATE/DELETE) y la cuenta de la app no tiene
    --   INSERT directo: un estado nuevo entra SOLO por acá (cambio 016).
    -- DÓNDE: modelos/HistorialEstado.php (botón "Cambiar estado" de Envíos y alta en
    --   Historial) y database/pruebas/datos_de_hoy.php.
    DECLARE v_mensaje VARCHAR(255);

    -- Paso 1: validar que existan envío, sucursal y estado. Sin esto el error sería el de la
    -- FK, en inglés y sin decir cuál dato falla.
    IF NOT EXISTS (SELECT 1 FROM envio WHERE nro_envio = p_nro_envio) THEN
        SET v_mensaje = CONCAT('El envío ', p_nro_envio, ' no existe.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM sucursal WHERE sucursal_cod = p_sucursal_cod) THEN
        SET v_mensaje = CONCAT('La sucursal ', p_sucursal_cod, ' no existe.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM estado_envio WHERE estado_cod = p_estado) THEN
        SET v_mensaje = CONCAT('El estado ', p_estado, ' no existe.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;

    -- Paso 2: insertar. Las reglas de fechas (no futura, no antes del último estado, nada
    -- después de uno final) las controla trigger_before_insert_historial_estado.
    -- Sin fecha = ahora.
    -- >> DISPARA en historial_estado (INSERT): trigger_before_insert_historial_estado (estado no futuro, en orden y nada después de uno final)
    INSERT INTO historial_estado (nro_envio, sucursal_cod, estado, fecha_hora, observacion)
    VALUES (p_nro_envio, p_sucursal_cod, p_estado, COALESCE(p_fecha_hora, NOW()), p_observacion);

    -- Paso 3: devolver el id nuevo por el parámetro OUT (la app lo lee con SELECT @id).
    SET p_id_historial = LAST_INSERT_ID();
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_cerrar_viaje(IN p_viaje_id INT, IN p_fecha_llegada DATETIME,
                                            OUT p_envios_actualizados INT)
    COMMENT 'Cierra un viaje: guarda la llegada real y pasa sus envíos a "En sucursal", todo en UNA transacción (o nada). Único camino para cerrar: botón "Cerrar viaje" (api/viajes.php, Viaje.php).'
BEGIN
    -- QUÉ: registra la llegada del viaje y el estado EN_SUCURSAL de cada envío que llevaba.
    -- POR QUÉ: son dos cambios que tienen que ir juntos. Si se cargara la llegada y fallara
    --   el historial, el viaje quedaría cerrado con envíos "En tránsito" para siempre.
    --   Desde el 022 es el ÚNICO camino: trigger_before_update_viaje rechaza la llegada si no
    --   viene de acá (@cerrando_viaje).
    -- DÓNDE: api/viajes.php (POST accion=cerrar) -> modelos/Viaje.php, botón "Cerrar viaje" en
    --   Viajes y en paginas/viajes/detalle.php; database/pruebas/datos_de_hoy.php.
    -- OJO: tiene su propio START TRANSACTION: no se llama dentro de otra transacción.
    DECLARE v_existe   TINYINT DEFAULT 0;
    DECLARE v_salida, v_llegada DATETIME;
    DECLARE v_destino  VARCHAR(10);
    DECLARE v_mensaje  VARCHAR(255);

    -- Manejador de errores: si CUALQUIER sentencia falla (un SIGNAL nuestro o de un trigger,
    -- un bloqueo, etc.), se apaga la marca, se deshace TODO (ROLLBACK) y se reenvía el mismo
    -- error a la app (RESIGNAL) para que el usuario vea el mensaje real.
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        SET @cerrando_viaje = NULL;
        ROLLBACK;
        RESIGNAL;
    END;

    -- Sin fecha = ahora.
    IF p_fecha_llegada IS NULL THEN
        SET p_fecha_llegada = NOW();
    END IF;

    START TRANSACTION;

    -- Paso 1: leer el viaje BLOQUEÁNDOLO (FOR UPDATE). Si dos personas lo cierran a la vez,
    -- la segunda espera al COMMIT de la primera y después ve que ya está cerrado.
    SELECT 1, fecha_salida, fecha_llegada, sucursal_destino_cod
      INTO v_existe, v_salida, v_llegada, v_destino
      FROM viaje WHERE viaje_id = p_viaje_id
       FOR UPDATE;

    -- Paso 2: validar con mensajes claros: que exista, que no esté cerrado y que ya haya salido.
    IF v_existe = 0 THEN
        SET v_mensaje = CONCAT('El viaje ', p_viaje_id, ' no existe.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
    IF v_llegada IS NOT NULL THEN
        SET v_mensaje = CONCAT('El viaje ', p_viaje_id, ' ya fue cerrado (llegó el ',
                               DATE_FORMAT(v_llegada, '%d/%m/%Y %H:%i'), ').');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
    IF v_salida > NOW() THEN
        SET v_mensaje = CONCAT('El viaje ', p_viaje_id, ' todavía no salió (sale el ',
                               DATE_FORMAT(v_salida, '%d/%m/%Y %H:%i'), ').');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;

    -- Paso 3: guardar la llegada. La marca @cerrando_viaje le avisa a
    -- trigger_before_update_viaje que el cambio viene de este procedimiento (cambio 022).
    -- El trigger igual controla llegada > salida y no futura.
    SET @cerrando_viaje = 1;
    -- >> DISPARA en viaje (UPDATE): trigger_before_update_viaje (llegada solo por cerrar_viaje, recursos, trasbordos y capacidad),
    --      trigger_after_update_viaje (audita cada columna que cambia)
    UPDATE viaje SET fecha_llegada = p_fecha_llegada WHERE viaje_id = p_viaje_id;
    SET @cerrando_viaje = NULL;

    -- Paso 4: un estado EN_SUCURSAL por cada envío del viaje que no esté terminado (un envío
    -- ya entregado o devuelto no admite estados nuevos). La observación distingue si llegó a
    -- su destino final o si es un trasbordo (sigue en otro viaje).
    -- Si algún estado viola una regla del historial, el handler deshace también el paso 3.
    -- >> DISPARA en historial_estado (INSERT): trigger_before_insert_historial_estado (estado no futuro, en orden y nada después de uno final)
    INSERT INTO historial_estado (nro_envio, sucursal_cod, estado, fecha_hora, observacion)
    SELECT x.nro_envio, v_destino, 'EN_SUCURSAL', p_fecha_llegada,
           CONCAT(IF(e.sucursal_dest_cod = v_destino, 'Llegó a la sucursal de destino en el viaje ',
                                                       'Trasbordo: llegó en el viaje '), p_viaje_id)
      FROM viaje_envio x
      JOIN envio e ON e.nro_envio = x.nro_envio
     WHERE x.viaje_id = p_viaje_id
       -- >> USA funcion_envio_terminado: 1 si el último estado es final (Entregado o Devuelto)
       AND funcion_envio_terminado(x.nro_envio) = 0;

    -- Paso 5: devolver cuántos envíos se actualizaron (OUT) y confirmar todo junto.
    SET p_envios_actualizados = ROW_COUNT();

    COMMIT;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_buscar_rutas(
    IN p_sucursal_origen  VARCHAR(10),
    IN p_sucursal_destino VARCHAR(10),
    IN p_peso             DECIMAL(8,2)
)
    COMMENT 'Sugiere viajes programados con lugar para llevar un envío: directos y con un trasbordo, ordenados por prioridad y llegada. Paso 3 del asistente Nuevo envío (api/viajes.php, Viaje.php).'
BEGIN
    -- QUÉ: lista hasta 40 opciones (1 o 2 viajes) para ir de una sucursal a otra con el peso dado.
    -- POR QUÉ en la base: la búsqueda cruza la vista de viajes programados consigo misma; hacerla
    --   en PHP sería traer todos los viajes. La recomendación es SUGERIDA: el usuario puede
    --   elegir otro viaje (la regla real la controla el trigger de viaje_envio).
    -- DÓNDE: api/viajes.php (GET de rutas) -> modelos/Viaje.php, paso 3 de paginas/nuevo_envio.
    DECLARE v_prov_origen, v_prov_destino INT;

    -- Paso 1: provincia de cada sucursal (se buscan viajes entre provincias, no solo entre
    -- las dos sucursales exactas).
    -- >> USA vista_sucursal_ubicacion: sucursal con localidad y provincia ("Sucursal X (Provincia)")
    SELECT provincia_cod INTO v_prov_origen  FROM vista_sucursal_ubicacion WHERE sucursal_cod = p_sucursal_origen;
    SELECT provincia_cod INTO v_prov_destino FROM vista_sucursal_ubicacion WHERE sucursal_cod = p_sucursal_destino;

    -- Paso 2: dos búsquedas unidas (UNION ALL), solo viajes que todavía no salieron y con lugar
    -- (columna libre de vista_viajes_programados >= peso). Prioridad:
    --   1 = directo entre las dos sucursales exactas      2 = directo entre las dos provincias
    --   3 = trasbordo que empieza y termina en las exactas 4 = trasbordo entre las provincias
    SELECT 'DIRECTO' AS tipo,
           IF(a.sucursal_origen_cod = p_sucursal_origen AND a.sucursal_destino_cod = p_sucursal_destino, 1, 2) AS prioridad,
           a.viaje_id AS viaje1_id, NULL AS viaje2_id, a.llegada_estimada AS llegada_final
      -- >> USA vista_viajes_programados: viajes que todavía no salieron, con kg libres
      FROM vista_viajes_programados a
     WHERE a.libre >= p_peso
       AND a.origen_provincia = v_prov_origen AND a.destino_provincia = v_prov_destino
    UNION ALL
    -- Trasbordo: viaje a + viaje b, mismas reglas que controla trigger_before_insert_viaje_envio.
    SELECT 'TRASBORDO',
           IF(a.sucursal_origen_cod = p_sucursal_origen AND b.sucursal_destino_cod = p_sucursal_destino, 3, 4),
           a.viaje_id, b.viaje_id, b.llegada_estimada
      FROM vista_viajes_programados a
      JOIN vista_viajes_programados b
        -- b sale de donde llega a
        ON b.sucursal_origen_cod = a.sucursal_destino_cod
        -- y después de la llegada estimada de a (salida + 24 h)
       AND b.fecha_salida >= a.llegada_estimada
     WHERE a.libre >= p_peso AND b.libre >= p_peso
       AND a.origen_provincia  = v_prov_origen
       AND b.destino_provincia = v_prov_destino
       -- si a ya llega a la provincia destino, es un directo (no hace falta trasbordo)
       AND a.destino_provincia <> v_prov_destino
    -- Paso 3: lo mejor primero; a igual prioridad, el que llega antes.
    ORDER BY prioridad, llegada_final
    LIMIT 40;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_resumen_por_sucursal(
    IN p_desde DATE,
    IN p_hasta DATE
)
    COMMENT 'Reporte por sucursal entre dos fechas: despachados, kg, con destino, entregados, viajes salidos y pendientes hoy. Pantalla Resumen por sucursal (api/sucursales.php, Sucursal.php).'
BEGIN
    -- QUÉ: una fila por sucursal con sus números del período.
    -- POR QUÉ en la base: son 6 conteos sobre tablas grandes; la base los hace sin mandar las
    --   filas a PHP. Recibe parámetros (desde/hasta), algo que una vista no puede.
    -- DÓNDE: paginas/resumen_sucursales -> api/sucursales.php -> modelos/Sucursal.php.
    -- Paso 1: fechas por defecto (sin desde = todo; sin hasta = hoy) y validación.
    SET p_desde = COALESCE(p_desde, '2000-01-01');
    SET p_hasta = COALESCE(p_hasta, CURDATE());
    IF p_desde > p_hasta THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha desde no puede ser posterior a la fecha hasta.';
    END IF;

    -- Paso 2: un conteo por columna (subconsultas por sucursal). Las fechas con hora se comparan
    -- con "< hasta + 1 día" para incluir todo el último día.
    SELECT * FROM (
        SELECT s.sucursal_cod, s.sucursal_completa,
               -- envíos que salen de la sucursal (y sus kg)
               (SELECT COUNT(*) FROM envio e
                 WHERE e.sucursal_orig_cod = s.sucursal_cod AND e.activo = 1
                   AND e.fecha_envio BETWEEN p_desde AND p_hasta) AS despachados,
               (SELECT COALESCE(SUM(e.peso_kg), 0) FROM envio e
                 WHERE e.sucursal_orig_cod = s.sucursal_cod AND e.activo = 1
                   AND e.fecha_envio BETWEEN p_desde AND p_hasta) AS kg_despachados,
               -- envíos que van hacia la sucursal
               (SELECT COUNT(*) FROM envio e
                 WHERE e.sucursal_dest_cod = s.sucursal_cod AND e.activo = 1
                   AND e.fecha_envio BETWEEN p_desde AND p_hasta) AS con_destino,
               -- entregas hechas en la sucursal y viajes que salieron de ella
               (SELECT COUNT(*) FROM historial_estado h
                 WHERE h.sucursal_cod = s.sucursal_cod AND h.estado = 'ENTREGADO'
                   AND h.fecha_hora >= p_desde AND h.fecha_hora < p_hasta + INTERVAL 1 DAY) AS entregados,
               (SELECT COUNT(*) FROM viaje v
                 WHERE v.sucursal_origen_cod = s.sucursal_cod
                   AND v.fecha_salida >= p_desde AND v.fecha_salida < p_hasta + INTERVAL 1 DAY) AS viajes_salidos,
               -- foto de HOY (no depende del período): envíos hacia la sucursal sin terminar.
               -- Es la columna lenta con muchos datos (función por fila, ver docs/defensa_indices).
               (SELECT COUNT(*) FROM envio e
                 WHERE e.sucursal_dest_cod = s.sucursal_cod AND e.activo = 1
                   -- >> USA funcion_envio_terminado: 1 si el último estado es final (Entregado o Devuelto)
                   AND funcion_envio_terminado(e.nro_envio) = 0) AS pendientes_hoy
          -- >> USA vista_sucursal_ubicacion: sucursal con localidad y provincia ("Sucursal X (Provincia)")
          FROM vista_sucursal_ubicacion s
    ) r
    -- Paso 3: no mostrar sucursales sin ningún movimiento; las de más despachos primero.
    WHERE despachados + con_destino + entregados + viajes_salidos + pendientes_hoy > 0
    ORDER BY despachados DESC, sucursal_cod;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_iniciar_sesion(
    IN  p_usuario_id INT,
    IN  p_token_hash CHAR(64),
    IN  p_ip         VARCHAR(45),
    IN  p_navegador  VARCHAR(255),
    OUT p_sesion_id  INT
)
    COMMENT 'Abre una sesión para un usuario activo y devuelve su id por OUT; antes cierra las vencidas. Lo llama el login (api/login.php -> Sesion.php) con la cuenta logitrack_login.'
BEGIN
    -- QUÉ: crea la fila de la sesión (se guarda el HASH SHA-256 del token, nunca el token).
    -- POR QUÉ (cambio 011): la sesión vive en la base y la base decide si sigue valiendo.
    --   La cuenta del login (rol_login) solo puede ejecutar esto, no escribir en sesion.
    -- DÓNDE: api/login.php -> iniciar_sesion() de config/session.php -> modelos/Sesion.php.
    -- Paso 1: el usuario tiene que existir y estar activo.
    IF NOT EXISTS (SELECT 1 FROM usuario WHERE usuario_id = p_usuario_id AND activo = 1) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El usuario no existe o está dado de baja.';
    END IF;

    -- Paso 2: limpieza. Se aprovecha cada login para cerrar las sesiones vencidas de todos (no
    -- hace falta una tarea programada).
    -- >> USA procedimiento_cerrar_sesiones_vencidas: cierra las sesiones con más de 30 min sin uso
    CALL procedimiento_cerrar_sesiones_vencidas();

    -- Paso 3: crear la sesión y devolver el id (OUT). Varias sesiones por usuario están permitidas.
    INSERT INTO sesion (usuario_id, token_hash, ip, navegador)
    VALUES (p_usuario_id, p_token_hash, p_ip, LEFT(p_navegador, 255));
    SET p_sesion_id = LAST_INSERT_ID();
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_cerrar_sesion(IN p_sesion_id INT, IN p_motivo VARCHAR(20))
    COMMENT 'Cierra una sesión abierta con un motivo (LOGOUT, FORZADA...). Lo usan el logout y la pantalla Sesiones del admin (Sesion.php).'
BEGIN
    -- << LA USAN: modelos/Sesion.php
    -- QUÉ: pone fin = ahora y el motivo (el ENUM motivo_cierre de la tabla controla los valores).
    -- DÓNDE: api/logout.php (botón Salir) y paginas/sesiones (admin cierra la sesión de otro)
    --   -> modelos/Sesion.php.
    UPDATE sesion SET fin = NOW(), motivo_cierre = p_motivo
     WHERE sesion_id = p_sesion_id AND fin IS NULL;
    -- Si no cambió ninguna fila, la sesión no existía o ya estaba cerrada: se avisa.
    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La sesión no existe o ya estaba cerrada.';
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_cerrar_sesiones_vencidas()
    COMMENT 'Marca como VENCIDA toda sesión abierta sin uso hace más de funcion_minutos_sesion() minutos. La llama procedimiento_iniciar_sesion y la pantalla Sesiones (Sesion.php).'
BEGIN
    -- QUÉ: cierra en lote las sesiones abandonadas (el usuario cerró el navegador sin salir).
    -- POR QUÉ: así la tabla sesion y la pantalla de sesiones abiertas reflejan la realidad.
    -- El fin se pone en el momento real del vencimiento (último uso + 30 min), no "ahora".
    UPDATE sesion
       -- >> USA funcion_minutos_sesion: minutos sin uso hasta que vence una sesión (30)
       SET fin = ultimo_acceso + INTERVAL funcion_minutos_sesion() MINUTE,
           motivo_cierre = 'VENCIDA'
     WHERE fin IS NULL
       AND ultimo_acceso < NOW() - INTERVAL funcion_minutos_sesion() MINUTE;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_validar_direccion_envio(IN p_direccion_id INT, IN p_destinatario INT)
    COMMENT 'Regla: la dirección de entrega tiene que ser una dirección activa del destinatario. La llaman trigger_before_insert_envio y trigger_before_update_envio.'
BEGIN
    -- << LA USAN: trigger_before_insert_envio, trigger_before_update_envio
    -- QUÉ: rechaza un envío que se entregaría en una dirección de otra persona o dada de baja.
    -- POR QUÉ un procedimiento: la misma regla se usa en el alta y en la edición del envío
    --   (dos triggers); así está escrita una sola vez (cambio 013).
    -- La segunda condición: si la dirección NO existe, no se avisa acá; lo rechaza la FK
    -- (así no hay dos mensajes para el mismo error).
    IF NOT EXISTS (SELECT 1 FROM direccion
                    WHERE direccion_id = p_direccion_id AND cliente_dni = p_destinatario AND activo = 1)
       AND p_direccion_id IN (SELECT direccion_id FROM direccion) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'La dirección de entrega tiene que ser una dirección activa del destinatario.';
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_validar_fecha_incidente(IN p_viaje_id INT, IN p_fecha DATETIME)
    COMMENT 'Regla: un incidente no es futuro y ocurre durante el viaje (entre la salida y la llegada). La llaman trigger_before_insert_incidente y trigger_before_update_incidente.'
BEGIN
    -- << LA USAN: trigger_before_insert_incidente, trigger_before_update_incidente
    -- QUÉ: valida la fecha de un incidente contra el viaje en el que pasó (cambio 009).
    -- POR QUÉ un procedimiento: misma regla para el alta y la edición (dos triggers).
    DECLARE v_salida, v_llegada DATETIME;
    DECLARE v_mensaje VARCHAR(255);

    -- Paso 1: no futuro.
    IF p_fecha > NOW() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha del incidente no puede estar en el futuro.';
    END IF;
    -- Paso 2: dentro del viaje. Si el viaje sigue en curso (sin llegada) solo se controla la salida.
    SELECT fecha_salida, fecha_llegada INTO v_salida, v_llegada FROM viaje WHERE viaje_id = p_viaje_id;
    IF p_fecha < v_salida THEN
        SET v_mensaje = CONCAT('El incidente no puede ser anterior a la salida del viaje (',
                               DATE_FORMAT(v_salida, '%d/%m/%Y %H:%i'), ').');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
    IF v_llegada IS NOT NULL AND p_fecha > v_llegada THEN
        SET v_mensaje = CONCAT('El incidente no puede ser posterior a la llegada del viaje (',
                               DATE_FORMAT(v_llegada, '%d/%m/%Y %H:%i'), ').');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_validar_recursos_viaje(
    IN p_viaje_id INT, IN p_salida DATETIME, IN p_patente VARCHAR(10), IN p_legajo INT
)
    COMMENT 'Reglas de vehículo y chofer de un viaje: activos, licencia especial si el vehículo la pide, y libres ese día. La llaman trigger_before_insert_viaje y trigger_before_update_viaje.'
BEGIN
    -- QUÉ: controla que el viaje se pueda hacer con ese vehículo y ese chofer.
    -- POR QUÉ un procedimiento: mismas reglas en el alta y en la edición del viaje (cambio 013).
    --   Desde el 020 estas reglas están SOLO acá (el PHP ya no las repite).
    -- p_viaje_id: en un alta llega 0; en una edición, el propio viaje (para no chocar consigo mismo).
    DECLARE v_vehiculo_activo, v_chofer_activo, v_especial TINYINT DEFAULT 0;
    DECLARE v_licencia VARCHAR(5);
    DECLARE v_mensaje VARCHAR(255);

    -- Paso 1: leer los datos del vehículo (activo, si pide licencia especial) y del chofer.
    SELECT ve.activo, tv.tipo_veh_requiere_lic_especial INTO v_vehiculo_activo, v_especial
      FROM vehiculo ve JOIN tipo_vehiculo tv ON tv.tipo_veh_cod = ve.tipo_veh_cod
     WHERE ve.vehiculo_patente = p_patente;
    SELECT activo, chofer_tipo_licencia INTO v_chofer_activo, v_licencia
      FROM chofer WHERE chofer_legajo = p_legajo;

    -- Paso 2: dados de baja. El "IN (SELECT ...)" evita avisar si no existen: eso lo rechaza la FK.
    IF v_vehiculo_activo = 0 AND p_patente IN (SELECT vehiculo_patente FROM vehiculo) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El vehículo está dado de baja.';
    END IF;
    IF v_chofer_activo = 0 AND p_legajo IN (SELECT chofer_legajo FROM chofer) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El chofer está dado de baja.';
    END IF;
    -- Paso 3: camión/semi con chofer sin licencia C o E (regla en funcion_licencia_maneja_especial).
    -- >> USA funcion_licencia_maneja_especial: 1 si la licencia maneja camión o semirremolque (C o E)
    IF v_especial = 1 AND funcion_licencia_maneja_especial(v_licencia) = 0 THEN
        SET v_mensaje = CONCAT('Ese vehículo pide licencia especial y el chofer tiene licencia ', v_licencia, '.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
    -- Paso 4: un vehículo y un chofer hacen como máximo un viaje por día.
    IF EXISTS (SELECT 1 FROM viaje WHERE vehiculo_patente = p_patente AND viaje_id <> p_viaje_id
                                     AND DATE(fecha_salida) = DATE(p_salida)) THEN
        SET v_mensaje = CONCAT('El vehículo ', p_patente, ' ya tiene otro viaje el ', DATE_FORMAT(p_salida, '%d/%m/%Y'), '.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
    IF EXISTS (SELECT 1 FROM viaje WHERE chofer_legajo = p_legajo AND viaje_id <> p_viaje_id
                                     AND DATE(fecha_salida) = DATE(p_salida)) THEN
        SET v_mensaje = CONCAT('El chofer ya tiene otro viaje el ', DATE_FORMAT(p_salida, '%d/%m/%Y'), '.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
END$$

DELIMITER ;
-- Esta rutina se había creado con otro sql_mode; se respeta el suyo.
SET SESSION sql_mode = 'NO_AUTO_VALUE_ON_ZERO';
DELIMITER $$

CREATE OR REPLACE DEFINER=`root`@`localhost` PROCEDURE procedimiento_asignar_envio_a_viaje(
    IN id_del_viaje    INT,
    IN numero_de_envio INT
)
    COMMENT 'Asigna un envío a un viaje (fila en viaje_envio). Único camino para asignar: asistente, Agregar envíos, viaje completo, Viajes-Envíos (ViajeEnvio.php) y datos_de_hoy.php.'
BEGIN
    -- QUÉ: inserta la asignación. Todas las reglas (viaje que no salió, capacidad con bloqueo,
    --   trasbordo, envío activo y no terminado) las controla trigger_before_insert_viaje_envio.
    -- POR QUÉ: la cuenta de la app no tiene INSERT sobre viaje_envio (cambio 016): solo esto.
    -- DÓNDE: api/asistente_envio.php, api/viajes.php (agregar_envios), api/viaje_completo.php,
    --   modelos/ViajeEnvio.php (asignarConProcedimiento) y database/pruebas/datos_de_hoy.php.
    DECLARE cantidad_asignaciones_existentes INT;

    -- Paso 1: si ya está en este viaje se avisa con un mensaje claro (si no, el error sería
    -- el de la clave duplicada).
    SELECT COUNT(*) INTO cantidad_asignaciones_existentes
    FROM viaje_envio
    WHERE viaje_id = id_del_viaje
      AND nro_envio = numero_de_envio;

    IF cantidad_asignaciones_existentes > 0 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'El envío ya está asignado a este viaje';
    ELSE
        -- Paso 2: insertar (acá se dispara el trigger con las reglas; el tramo lo pone él).
        -- >> DISPARA en viaje_envio (INSERT): trigger_before_insert_viaje_envio (tramo, trasbordo, viaje que no salió y capacidad (FOR UPDATE))
        INSERT INTO viaje_envio (viaje_id, nro_envio)
        VALUES (id_del_viaje, numero_de_envio);
        SELECT 'Envío asignado correctamente' AS mensaje;
    END IF;
END$$

DELIMITER ;
SET SESSION sql_mode = 'NO_ZERO_IN_DATE,NO_ZERO_DATE,NO_ENGINE_SUBSTITUTION';
DELIMITER $$

-- =====================================================================================
-- TRIGGERS (se disparan solos con INSERT/UPDATE/DELETE; nadie los llama)
--   BEFORE = controlan y pueden rechazar con SIGNAL (la fila no se guarda).
--   AFTER  = la fila ya se guardó: registran consecuencias (historial, auditoría, sesiones).
--   Si un trigger falla, falla la sentencia entera (y la transacción de la app hace ROLLBACK).
-- =====================================================================================

-- ---------------------------------- ENVIO ----------------------------------------------

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_insert_envio
BEFORE INSERT ON envio
FOR EACH ROW
BEGIN
    -- CUÁNDO: alta de un envío (procedimiento_crear_envio: Envíos y asistente).
    -- QUÉ: fecha_envio = día en que se recibe el paquete: no puede ser futura (cambio 009).
    IF NEW.fecha_envio > CURDATE() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha del envío no puede ser futura.';
    END IF;
    -- La dirección de entrega tiene que ser del destinatario (regla compartida con el UPDATE).
    -- >> USA procedimiento_validar_direccion_envio: la dirección de entrega tiene que ser del destinatario
    CALL procedimiento_validar_direccion_envio(NEW.direccion_entrega_id, NEW.destinatario_dni);
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_after_insert_envio
AFTER INSERT ON envio
FOR EACH ROW
BEGIN
    -- CUÁNDO: después de guardar un envío nuevo.
    -- QUÉ 1: todo envío nace con el estado RECIBIDO en su sucursal de origen. Lo hace la base
    --   (no la app) para que NUNCA quede un envío sin historial (cambio 002: antes se duplicaba).
    -- >> DISPARA en historial_estado (INSERT): trigger_before_insert_historial_estado (estado no futuro, en orden y nada después de uno final)
    INSERT INTO historial_estado (nro_envio, sucursal_cod, estado, fecha_hora, observacion)
    VALUES (NEW.nro_envio, NEW.sucursal_orig_cod, 'RECIBIDO', NOW(),
            'Estado inicial registrado automáticamente por trigger');

    -- QUÉ 2 (cambio 022): auditoría del alta, una fila con el resumen (campo '*').
    -- >> USA procedimiento_auditar: guarda una fila en auditoria (tabla, clave, campo, antes, después, usuario)
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'INSERT', '*', NULL,
         CONCAT('Fecha ', DATE_FORMAT(NEW.fecha_envio, '%d/%m/%Y'), ', ', NEW.peso_kg, ' kg, ',
                NEW.sucursal_orig_cod, ' -> ', NEW.sucursal_dest_cod,
                ', remitente ', NEW.remitente_dni, ', destinatario ', NEW.destinatario_dni));
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_update_envio
BEFORE UPDATE ON envio
FOR EACH ROW
BEGIN
    -- CUÁNDO: edición de un envío (pantalla Envíos). Cada control corre solo si cambió su
    --   columna (así una baja lógica o un cambio menor no revalida todo).
    DECLARE v_primer_estado DATETIME;
    DECLARE v_viaje INT;
    DECLARE v_libre DECIMAL(10,2);
    DECLARE v_mensaje VARCHAR(255);

    -- 1) Fecha del envío: no futura y no posterior a su primer estado (el historial es
    --    inmutable: la fecha se adapta al historial, no al revés). Cambio 009.
    IF NEW.fecha_envio <> OLD.fecha_envio THEN
        IF NEW.fecha_envio > CURDATE() THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha del envío no puede ser futura.';
        END IF;
        SELECT MIN(fecha_hora) INTO v_primer_estado FROM historial_estado WHERE nro_envio = NEW.nro_envio;
        IF NEW.fecha_envio > DATE(v_primer_estado) THEN
            SET v_mensaje = CONCAT('La fecha del envío no puede ser posterior a su primer estado (',
                                   DATE_FORMAT(v_primer_estado, '%d/%m/%Y'), ').');
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
        END IF;
    END IF;

    -- 2) Más peso (cambio 022): si el envío va en viajes, cada viaje tiene que seguir teniendo
    --    lugar. Ejemplo: un envío de 10 kg en una moto de 50 kg no puede pasar a 500 kg.
    IF NEW.peso_kg > OLD.peso_kg THEN
        -- 2a) Bloquear los viajes del envío (FOR UPDATE), igual que al asignar: así nadie le
        --     agrega carga mientras se controla (el COUNT es solo para poder bloquear).
        SELECT COUNT(*) INTO v_viaje
          FROM viaje
         WHERE viaje_id IN (SELECT viaje_id FROM viaje_envio WHERE nro_envio = NEW.nro_envio)
           FOR UPDATE;

        -- 2b) Buscar un viaje donde no entre: carga actual (con bloqueo) - peso viejo + peso nuevo.
        SET v_viaje = NULL;
        SELECT x.viaje_id,
               -- >> USA funcion_carga_viaje_bloqueando: kg que lleva el viaje, leídos con bloqueo (LOCK IN SHARE MODE)
               tv.tipo_veh_capacidad_kg - (funcion_carga_viaje_bloqueando(x.viaje_id) - OLD.peso_kg)
          INTO v_viaje, v_libre
          FROM viaje_envio x
          JOIN viaje v          ON v.viaje_id          = x.viaje_id
          JOIN vehiculo ve      ON ve.vehiculo_patente = v.vehiculo_patente
          JOIN tipo_vehiculo tv ON tv.tipo_veh_cod     = ve.tipo_veh_cod
         WHERE x.nro_envio = NEW.nro_envio
           AND funcion_carga_viaje_bloqueando(x.viaje_id) - OLD.peso_kg + NEW.peso_kg > tv.tipo_veh_capacidad_kg
         LIMIT 1;

        -- 2c) Si hay uno, rechazar diciendo cuántos kg quedan para este envío.
        IF v_viaje IS NOT NULL THEN
            SET v_mensaje = CONCAT('El envío ', NEW.nro_envio, ' va en el viaje ', v_viaje, ': para este envío quedan ',
                                   FORMAT(GREATEST(v_libre, 0), 2, 'es_AR'), ' kg y el peso nuevo es ',
                                   FORMAT(NEW.peso_kg, 2, 'es_AR'), ' kg.');
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
        END IF;
    END IF;

    -- 3) Si cambia la dirección o el destinatario, la dirección sigue siendo del destinatario.
    IF NEW.direccion_entrega_id <> OLD.direccion_entrega_id OR NEW.destinatario_dni <> OLD.destinatario_dni THEN
        -- >> USA procedimiento_validar_direccion_envio: la dirección de entrega tiene que ser del destinatario
        CALL procedimiento_validar_direccion_envio(NEW.direccion_entrega_id, NEW.destinatario_dni);
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_after_update_envio
AFTER UPDATE ON envio
FOR EACH ROW
BEGIN
    -- CUÁNDO: después de editar un envío (o darlo de baja: activo 1 -> 0).
    DECLARE v_sucursal_actual VARCHAR(10);

    -- 1) Auditoría: una llamada por columna; procedimiento_auditar guarda solo las que cambiaron.
    -- >> USA procedimiento_auditar: guarda una fila en auditoria (tabla, clave, campo, antes, después, usuario)
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'fecha_envio', OLD.fecha_envio, NEW.fecha_envio);
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'peso_kg', OLD.peso_kg, NEW.peso_kg);
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'tipo_cont_cod', OLD.tipo_cont_cod, NEW.tipo_cont_cod);
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'remitente_dni', OLD.remitente_dni, NEW.remitente_dni);
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'destinatario_dni', OLD.destinatario_dni, NEW.destinatario_dni);
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'sucursal_orig_cod', OLD.sucursal_orig_cod, NEW.sucursal_orig_cod);
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'sucursal_dest_cod', OLD.sucursal_dest_cod, NEW.sucursal_dest_cod);
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'direccion_entrega_id', OLD.direccion_entrega_id, NEW.direccion_entrega_id);
    CALL procedimiento_auditar('envio', NEW.nro_envio, 'UPDATE', 'activo', OLD.activo, NEW.activo);

    -- 2) Si cambió el destino, queda en el historial un estado REDIRIGIDO, registrado en la
    --    sucursal donde está el envío AHORA (la de su último estado; cambio 013).
    IF NEW.sucursal_dest_cod <> OLD.sucursal_dest_cod THEN
        SELECT sucursal_cod INTO v_sucursal_actual
          FROM historial_estado WHERE nro_envio = NEW.nro_envio
         ORDER BY fecha_hora DESC, id_historial DESC LIMIT 1;
        -- >> DISPARA en historial_estado (INSERT): trigger_before_insert_historial_estado (estado no futuro, en orden y nada después de uno final)
        INSERT INTO historial_estado (nro_envio, sucursal_cod, estado, fecha_hora, observacion)
        VALUES (NEW.nro_envio, COALESCE(v_sucursal_actual, NEW.sucursal_orig_cod), 'REDIRIGIDO', NOW(),
                CONCAT('Destino cambiado de la sucursal ', OLD.sucursal_dest_cod, ' a la ', NEW.sucursal_dest_cod));
    END IF;
END$$

-- ---------------------------------- HISTORIAL_ESTADO -----------------------------------

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_insert_historial_estado
BEFORE INSERT ON historial_estado
FOR EACH ROW
BEGIN
    -- << LO DISPARAN (INSERT en historial_estado): procedimiento_registrar_estado_envio,
    --      procedimiento_cerrar_viaje, trigger_after_insert_envio, trigger_after_update_envio
    -- CUÁNDO: cada estado nuevo (registrar_estado_envio, cerrar_viaje, triggers de envio).
    -- QUÉ: reglas de fechas del recorrido (cambio 009). Están acá y no en el procedimiento
    --   porque los estados también entran por otros caminos: así ninguno se las saltea.
    DECLARE v_fecha_envio DATE;
    DECLARE v_ultima_fecha DATETIME;
    DECLARE v_ultimo_nombre VARCHAR(100);
    DECLARE v_ultimo_final TINYINT DEFAULT 0;
    DECLARE v_mensaje VARCHAR(255);

    -- 1) No se registra algo que todavía no pasó.
    IF NEW.fecha_hora > NOW() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha y hora del estado no puede estar en el futuro.';
    END IF;

    -- 2) Ni antes de que se recibiera el paquete.
    SELECT fecha_envio INTO v_fecha_envio FROM envio WHERE nro_envio = NEW.nro_envio;
    IF DATE(NEW.fecha_hora) < v_fecha_envio THEN
        SET v_mensaje = CONCAT('Envío ', NEW.nro_envio, ': el estado no puede ser anterior a la fecha del envío (',
                               DATE_FORMAT(v_fecha_envio, '%d/%m/%Y'), ').');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;

    -- 3) Leer el último estado actual (con su nombre y si es final) para los dos controles finales.
    SELECT h.fecha_hora, e.estado_nombre, e.es_final
      INTO v_ultima_fecha, v_ultimo_nombre, v_ultimo_final
      FROM historial_estado h JOIN estado_envio e ON e.estado_cod = h.estado
     WHERE h.nro_envio = NEW.nro_envio
     ORDER BY h.fecha_hora DESC, h.id_historial DESC
     LIMIT 1;

    -- 4) Después de Entregado o Devuelto no hay más estados.
    IF v_ultimo_final = 1 THEN
        SET v_mensaje = CONCAT('El envío ', NEW.nro_envio, ' ya está "', v_ultimo_nombre, '": no admite estados nuevos.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
    -- 5) El historial va siempre hacia adelante: nada antes del último estado.
    IF NEW.fecha_hora < v_ultima_fecha THEN
        SET v_mensaje = CONCAT('Envío ', NEW.nro_envio, ': el estado no puede ser anterior al último ("', v_ultimo_nombre,
                               '", ', DATE_FORMAT(v_ultima_fecha, '%d/%m/%Y %H:%i'), ').');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_update_historial_estado
BEFORE UPDATE ON historial_estado
FOR EACH ROW
BEGIN
    -- << LO DISPARAN (UPDATE en historial_estado): database/pruebas/datos_de_hoy.php
    -- QUÉ: el historial es INMUTABLE (cambio 013): es el registro de lo que pasó. Un error se
    --   corrige con un estado nuevo, no editando el viejo. Vale para cualquiera, incluso root.
    -- @mantenimiento = 1: excepción solo para limpiar datos de prueba, en esa conexión.
    IF COALESCE(@mantenimiento, 0) <> 1 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'El historial de estados no se modifica: para cambiar el estado de un envío, registrá un estado nuevo.';
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_delete_historial_estado
BEFORE DELETE ON historial_estado
FOR EACH ROW
BEGIN
    -- << LO DISPARAN (DELETE en historial_estado): database/pruebas/datos_de_hoy.php
    -- QUÉ: tampoco se borra (mismo motivo que el UPDATE). Excepción: @mantenimiento = 1.
    IF COALESCE(@mantenimiento, 0) <> 1 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'El historial de estados no se borra: es el registro de todo el recorrido del envío.';
    END IF;
END$$

-- ---------------------------------- INCIDENTE ------------------------------------------

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_insert_incidente
BEFORE INSERT ON incidente
FOR EACH ROW
BEGIN
    -- CUÁNDO: alta de un incidente (pantalla Incidentes). QUÉ: no futuro y dentro del viaje.
    -- >> USA procedimiento_validar_fecha_incidente: el incidente tiene que caer dentro del viaje
    CALL procedimiento_validar_fecha_incidente(NEW.viaje_id, NEW.fecha_hora);
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_update_incidente
BEFORE UPDATE ON incidente
FOR EACH ROW
BEGIN
    -- CUÁNDO: edición. Solo revalida si cambió la fecha o el viaje.
    IF NEW.fecha_hora <> OLD.fecha_hora OR NEW.viaje_id <> OLD.viaje_id THEN
        -- >> USA procedimiento_validar_fecha_incidente: el incidente tiene que caer dentro del viaje
        CALL procedimiento_validar_fecha_incidente(NEW.viaje_id, NEW.fecha_hora);
    END IF;
END$$

-- ---------------------------------- USUARIO --------------------------------------------

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_after_insert_usuario
AFTER INSERT ON usuario
FOR EACH ROW
BEGIN
    -- QUÉ (cambio 022): auditoría del alta de un usuario (pantalla Usuarios, admin).
    -- La contraseña NO se guarda en la auditoría, ni siquiera el hash.
    -- >> USA procedimiento_auditar: guarda una fila en auditoria (tabla, clave, campo, antes, después, usuario)
    CALL procedimiento_auditar('usuario', NEW.usuario_id, 'INSERT', '*', NULL,
         CONCAT('Usuario ', NEW.username, ', rol ', NEW.rol));
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_after_update_usuario
AFTER UPDATE ON usuario
FOR EACH ROW
BEGIN
    -- CUÁNDO: edición de un usuario (pantalla Usuarios, admin).
    -- 1) Auditoría por columna. De la contraseña solo queda que cambió (nunca el valor).
    -- >> USA procedimiento_auditar: guarda una fila en auditoria (tabla, clave, campo, antes, después, usuario)
    CALL procedimiento_auditar('usuario', NEW.usuario_id, 'UPDATE', 'username', OLD.username, NEW.username);
    CALL procedimiento_auditar('usuario', NEW.usuario_id, 'UPDATE', 'rol', OLD.rol, NEW.rol);
    CALL procedimiento_auditar('usuario', NEW.usuario_id, 'UPDATE', 'activo', OLD.activo, NEW.activo);
    IF NOT (OLD.password_hash <=> NEW.password_hash) THEN
        CALL procedimiento_auditar('usuario', NEW.usuario_id, 'UPDATE', 'contraseña', '(anterior)', '(cambiada)');
    END IF;

    -- 2) Seguridad (cambio 011): si se da de baja o cambia de rol, sus sesiones abiertas se
    --    cierran YA. Si no, alguien dado de baja seguiría usando el sistema hasta que venza
    --    su sesión, o un ex admin seguiría con permisos de admin.
    IF OLD.activo = 1 AND NEW.activo = 0 THEN
        UPDATE sesion SET fin = NOW(), motivo_cierre = 'BAJA_USUARIO'
         WHERE usuario_id = NEW.usuario_id AND fin IS NULL;
    ELSEIF NOT (OLD.rol <=> NEW.rol) THEN
        UPDATE sesion SET fin = NOW(), motivo_cierre = 'CAMBIO_ROL'
         WHERE usuario_id = NEW.usuario_id AND fin IS NULL;
    END IF;
END$$

-- ---------------------------------- VIAJE ----------------------------------------------

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_insert_viaje
BEFORE INSERT ON viaje
FOR EACH ROW
BEGIN
    -- CUÁNDO: alta de un viaje (Viajes, asistente "crear nuevo", viaje completo).
    -- 1) Si viene con llegada (carga histórica), tiene que ser después de la salida y no futura.
    --    La app ya no ofrece cargar la llegada: eso es "Cerrar viaje" (022).
    IF NEW.fecha_llegada IS NOT NULL AND NEW.fecha_llegada <= NEW.fecha_salida THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha de llegada debe ser posterior a la fecha de salida';
    END IF;
    IF NEW.fecha_llegada IS NOT NULL AND NEW.fecha_llegada > NOW() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La llegada real no puede estar en el futuro.';
    END IF;
    -- 2) Vehículo y chofer activos, licencia y libres ese día (0 = viaje nuevo, sin id todavía).
    -- >> USA procedimiento_validar_recursos_viaje: vehículo y chofer activos, libres ese día y licencia correcta
    CALL procedimiento_validar_recursos_viaje(0, NEW.fecha_salida, NEW.vehiculo_patente, NEW.chofer_legajo);
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_after_insert_viaje
AFTER INSERT ON viaje
FOR EACH ROW
BEGIN
    -- QUÉ (cambio 022): auditoría del alta del viaje, una fila con el resumen.
    -- >> USA procedimiento_auditar: guarda una fila en auditoria (tabla, clave, campo, antes, después, usuario)
    CALL procedimiento_auditar('viaje', NEW.viaje_id, 'INSERT', '*', NULL,
         CONCAT('Salida ', DATE_FORMAT(NEW.fecha_salida, '%d/%m/%Y %H:%i'), ', ', NEW.sucursal_origen_cod, ' -> ',
                NEW.sucursal_destino_cod, ', vehículo ', NEW.vehiculo_patente, ', chofer ', NEW.chofer_legajo));
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_update_viaje
BEFORE UPDATE ON viaje
FOR EACH ROW
BEGIN
    -- CUÁNDO: edición de un viaje (Viajes) y el cierre (procedimiento_cerrar_viaje).
    DECLARE v_capacidad DECIMAL(10,2);

    -- 1) Llegada real (cambio 022): se carga SOLO con "Cerrar viaje" (que marca @cerrando_viaje)
    --    y una vez cargada no se cambia, porque el historial inmutable de sus envíos ya tiene esa
    --    fecha. Excepción para datos de prueba: @mantenimiento = 1.
    IF NOT (OLD.fecha_llegada <=> NEW.fecha_llegada) AND COALESCE(@mantenimiento, 0) <> 1 THEN
        IF OLD.fecha_llegada IS NOT NULL THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'El viaje ya está cerrado: la llegada no se cambia (el historial de sus envíos ya tiene esa fecha).';
        END IF;
        IF COALESCE(@cerrando_viaje, 0) <> 1 THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'La llegada se registra con el botón "Cerrar viaje" (así sus envíos quedan "En sucursal").';
        END IF;
    END IF;

    -- 2) Llegada posterior a la salida y no futura (solo si la llegada es nueva o cambió).
    IF NEW.fecha_llegada IS NOT NULL AND NEW.fecha_llegada <= NEW.fecha_salida THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha de llegada debe ser posterior a la fecha de salida';
    END IF;
    IF NEW.fecha_llegada IS NOT NULL AND NEW.fecha_llegada > NOW()
       AND (OLD.fecha_llegada IS NULL OR NEW.fecha_llegada <> OLD.fecha_llegada) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La llegada real no puede estar en el futuro.';
    END IF;

    -- 3) Recursos: solo si cambió el vehículo, el chofer o el DÍA de salida (pasa el propio id
    --    para no chocar consigo mismo en "ya tiene otro viaje ese día").
    IF NEW.vehiculo_patente <> OLD.vehiculo_patente OR NEW.chofer_legajo <> OLD.chofer_legajo
       OR DATE(NEW.fecha_salida) <> DATE(OLD.fecha_salida) THEN
        -- >> USA procedimiento_validar_recursos_viaje: vehículo y chofer activos, libres ese día y licencia correcta
        CALL procedimiento_validar_recursos_viaje(NEW.viaje_id, NEW.fecha_salida, NEW.vehiculo_patente, NEW.chofer_legajo);
    END IF;

    -- 4) Trasbordos (cambio 009): si cambia la salida o la ruta, no se puede romper un trasbordo
    --    que HOY es válido (la condición OLD... evita rechazar por datos viejos que ya eran malos).
    IF NEW.fecha_salida <> OLD.fecha_salida OR NEW.sucursal_origen_cod <> OLD.sucursal_origen_cod
       OR NEW.sucursal_destino_cod <> OLD.sucursal_destino_cod THEN

        -- 4a) Este viaje es el TRAMO 1: el tramo 2 tiene que salir de donde llega este y
        --     después de su llegada estimada (salida + 24 h).
        IF EXISTS (SELECT 1
                     FROM viaje_envio a
                     JOIN viaje_envio b ON b.nro_envio = a.nro_envio AND b.tramo = a.tramo + 1
                     JOIN viaje sig     ON sig.viaje_id = b.viaje_id
                    WHERE a.viaje_id = NEW.viaje_id
                      AND sig.sucursal_origen_cod = OLD.sucursal_destino_cod
                      AND sig.fecha_salida >= OLD.fecha_salida + INTERVAL 24 HOUR
                      AND (sig.sucursal_origen_cod <> NEW.sucursal_destino_cod
                           OR sig.fecha_salida < NEW.fecha_salida + INTERVAL 24 HOUR)) THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'El cambio rompe un trasbordo: hay envíos que siguen en otro viaje que sale de donde llega este y después de su llegada estimada.';
        END IF;

        -- 4b) Este viaje es el TRAMO 2: tiene que salir de donde llega el tramo 1 y después de
        --     su llegada estimada.
        IF EXISTS (SELECT 1
                     FROM viaje_envio b
                     JOIN viaje_envio a ON a.nro_envio = b.nro_envio AND a.tramo = b.tramo - 1
                     JOIN viaje ant     ON ant.viaje_id = a.viaje_id
                    WHERE b.viaje_id = NEW.viaje_id
                      AND ant.sucursal_destino_cod = OLD.sucursal_origen_cod
                      AND OLD.fecha_salida >= ant.llegada_estimada
                      AND (ant.sucursal_destino_cod <> NEW.sucursal_origen_cod
                           OR NEW.fecha_salida < ant.llegada_estimada)) THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'El cambio rompe un trasbordo: hay envíos que llegan en otro viaje y este tiene que salir de esa sucursal después de su llegada estimada.';
        END IF;
    END IF;

    -- 5) Capacidad (017): si cambia el vehículo, el nuevo tiene que poder con la carga actual,
    --    leída CON bloqueo (para que nadie agregue envíos mientras se controla).
    IF NEW.vehiculo_patente <> OLD.vehiculo_patente THEN
        SELECT tv.tipo_veh_capacidad_kg INTO v_capacidad
          FROM vehiculo ve JOIN tipo_vehiculo tv ON tv.tipo_veh_cod = ve.tipo_veh_cod
         WHERE ve.vehiculo_patente = NEW.vehiculo_patente;
        -- >> USA funcion_carga_viaje_bloqueando: kg que lleva el viaje, leídos con bloqueo (LOCK IN SHARE MODE)
        IF funcion_carga_viaje_bloqueando(NEW.viaje_id) > v_capacidad THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El vehículo nuevo no tiene capacidad para la carga que ya lleva el viaje.';
        END IF;
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_after_update_viaje
AFTER UPDATE ON viaje
FOR EACH ROW
BEGIN
    -- QUÉ: auditoría por columna (botón "Ver cambios" de Viajes). Incluye la llegada del cierre.
    -- >> USA procedimiento_auditar: guarda una fila en auditoria (tabla, clave, campo, antes, después, usuario)
    CALL procedimiento_auditar('viaje', NEW.viaje_id, 'UPDATE', 'fecha_salida', OLD.fecha_salida, NEW.fecha_salida);
    CALL procedimiento_auditar('viaje', NEW.viaje_id, 'UPDATE', 'fecha_llegada', OLD.fecha_llegada, NEW.fecha_llegada);
    CALL procedimiento_auditar('viaje', NEW.viaje_id, 'UPDATE', 'sucursal_origen_cod', OLD.sucursal_origen_cod, NEW.sucursal_origen_cod);
    CALL procedimiento_auditar('viaje', NEW.viaje_id, 'UPDATE', 'sucursal_destino_cod', OLD.sucursal_destino_cod, NEW.sucursal_destino_cod);
    CALL procedimiento_auditar('viaje', NEW.viaje_id, 'UPDATE', 'vehiculo_patente', OLD.vehiculo_patente, NEW.vehiculo_patente);
    CALL procedimiento_auditar('viaje', NEW.viaje_id, 'UPDATE', 'chofer_legajo', OLD.chofer_legajo, NEW.chofer_legajo);
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_delete_viaje
BEFORE DELETE ON viaje
FOR EACH ROW
BEGIN
    -- << LO DISPARAN (DELETE en viaje): database/pruebas/datos_de_hoy.php, modelos/Viaje.php
    -- QUÉ: no se borra un viaje que lleva envíos (quedarían sin su recorrido). Primero hay
    --   que quitar las asignaciones. Mensaje claro en vez del error de la FK.
    DECLARE cantidad_envios_asignados INT;

    SELECT COUNT(*) INTO cantidad_envios_asignados
    FROM viaje_envio
    WHERE viaje_id = OLD.viaje_id;

    IF cantidad_envios_asignados > 0 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'No se puede eliminar el viaje porque tiene envíos asignados';
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_after_delete_viaje
AFTER DELETE ON viaje
FOR EACH ROW
BEGIN
    -- QUÉ: auditoría del borrado: guarda cómo era el viaje (el dato ya no existe en la tabla).
    -- >> USA procedimiento_auditar: guarda una fila en auditoria (tabla, clave, campo, antes, después, usuario)
    CALL procedimiento_auditar('viaje', OLD.viaje_id, 'DELETE', '*',
         CONCAT('Salida ', DATE_FORMAT(OLD.fecha_salida, '%d/%m/%Y %H:%i'), ', ', OLD.sucursal_origen_cod, ' -> ',
                OLD.sucursal_destino_cod, ', vehículo ', OLD.vehiculo_patente, ', chofer ', OLD.chofer_legajo),
         NULL);
END$$

-- ---------------------------------- VIAJE_ENVIO ----------------------------------------

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_insert_viaje_envio
BEFORE INSERT ON viaje_envio
FOR EACH ROW
BEGIN
    -- CUÁNDO: cada asignación de un envío a un viaje (procedimiento_asignar_envio_a_viaje).
    -- QUÉ: TODAS las reglas de la asignación están acá (cambios 007, 009, 017, 020); el PHP
    --   solo arma la transacción. Es el trigger más importante del sistema.
    DECLARE v_tramo_anterior INT;
    DECLARE v_origen, v_destino_anterior VARCHAR(10);
    DECLARE v_salida, v_llegada_real, v_llegada_anterior DATETIME;
    DECLARE v_capacidad, v_peso DECIMAL(10,2);
    DECLARE v_fecha_envio DATE;
    DECLARE v_activo, v_final TINYINT DEFAULT 0;
    DECLARE v_estado VARCHAR(100);
    DECLARE v_carga DECIMAL(10,2);
    DECLARE v_mensaje VARCHAR(255);

    -- 1) Leer el viaje BLOQUEÁNDOLO (FOR UPDATE, cambio 017). Dos asignaciones al mismo viaje
    --    hacen fila acá: la segunda espera el COMMIT de la primera y después ve su carga.
    --    Regla: bloquear primero y leer después.
    SELECT v.sucursal_origen_cod, v.fecha_salida, v.fecha_llegada, tv.tipo_veh_capacidad_kg
      INTO v_origen, v_salida, v_llegada_real, v_capacidad
      FROM viaje v
      JOIN vehiculo ve      ON ve.vehiculo_patente = v.vehiculo_patente
      JOIN tipo_vehiculo tv ON tv.tipo_veh_cod     = ve.tipo_veh_cod
     WHERE v.viaje_id = NEW.viaje_id
       FOR UPDATE;

    -- 2) Solo viajes que todavía no salieron (ni cerrados).
    IF v_llegada_real IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El viaje ya terminó: no se le pueden agregar envíos.';
    END IF;
    IF v_salida <= NOW() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El viaje ya salió: no se le pueden agregar envíos.';
    END IF;

    -- 3) El envío: activo, recibido antes de que salga el viaje y no terminado.
    SELECT peso_kg, fecha_envio, activo INTO v_peso, v_fecha_envio, v_activo
      FROM envio WHERE nro_envio = NEW.nro_envio;
    IF v_activo = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El envío está dado de baja.';
    END IF;
    IF DATE(v_salida) < v_fecha_envio THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El viaje sale antes de la fecha del envío.';
    END IF;
    -- v_estado se usa dos veces: primero el código y después el nombre (para el mensaje).
    -- >> USA funcion_ultimo_estado: código del último estado del envío
    SET v_estado = funcion_ultimo_estado(NEW.nro_envio);
    SELECT es_final, estado_nombre INTO v_final, v_estado
      FROM estado_envio WHERE estado_cod = v_estado;
    IF v_final = 1 THEN
        SET v_mensaje = CONCAT('El envío ya está "', v_estado, '": no se puede asignar a un viaje.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;

    -- 4) Tramo (cambio 007): lo calcula la base, no la app. 1 = primer viaje, 2 = trasbordo.
    --    Máximo un trasbordo.
    SELECT COALESCE(MAX(tramo), 0) INTO v_tramo_anterior FROM viaje_envio WHERE nro_envio = NEW.nro_envio;
    SET NEW.tramo = v_tramo_anterior + 1;
    IF NEW.tramo > 2 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Un envío puede tener como máximo un trasbordo (dos viajes).';
    END IF;

    -- 5) Si es trasbordo: sale de donde llega el viaje anterior y después de su llegada estimada.
    IF v_tramo_anterior > 0 THEN
        SELECT v.sucursal_destino_cod, v.llegada_estimada
          INTO v_destino_anterior, v_llegada_anterior
          FROM viaje_envio x JOIN viaje v ON v.viaje_id = x.viaje_id
         WHERE x.nro_envio = NEW.nro_envio AND x.tramo = v_tramo_anterior;
        IF v_origen <> v_destino_anterior THEN
            SET v_mensaje = CONCAT('El trasbordo tiene que salir de la sucursal ', v_destino_anterior,
                                   ', donde llega el viaje anterior.');
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
        END IF;
        IF v_salida < v_llegada_anterior THEN
            SET v_mensaje = CONCAT('El segundo viaje sale antes de que llegue el primero (llegada estimada: ',
                                   DATE_FORMAT(v_llegada_anterior, '%d/%m %H:%i'), ').');
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
        END IF;
    END IF;

    -- 6) Capacidad: carga leída CON bloqueo (funcion_carga_viaje_bloqueando) + este envío. Con
    --    la lectura normal, en REPEATABLE READ, dos asignaciones simultáneas superaban la
    --    capacidad (moto de 50 kg con 60 kg: probado en database/pruebas/demo_concurrencia.sh).
    -- >> USA funcion_carga_viaje_bloqueando: kg que lleva el viaje, leídos con bloqueo (LOCK IN SHARE MODE)
    SET v_carga = funcion_carga_viaje_bloqueando(NEW.viaje_id);
    IF v_carga + v_peso > v_capacidad THEN
        SET v_mensaje = CONCAT('El viaje ', NEW.viaje_id, ' no tiene lugar: quedan ',
                               FORMAT(GREATEST(v_capacidad - v_carga, 0), 2, 'es_AR'),
                               ' kg libres y el envío pesa ', FORMAT(v_peso, 2, 'es_AR'), ' kg.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
    END IF;
END$$

CREATE OR REPLACE DEFINER=`root`@`localhost` TRIGGER trigger_before_delete_viaje_envio
BEFORE DELETE ON viaje_envio
FOR EACH ROW
BEGIN
    -- << LO DISPARAN (DELETE en viaje_envio): database/pruebas/datos_de_hoy.php,
    --      modelos/ViajeEnvio.php
    -- CUÁNDO: quitar un envío de un viaje (Viajes-Envíos, detalle del viaje).
    -- QUÉ: no se quita el tramo 1 si existe el tramo 2: el envío quedaría "viajando" desde
    --   una sucursal a la que nunca llegó. Primero se quita el tramo siguiente.
    IF EXISTS (SELECT 1 FROM viaje_envio WHERE nro_envio = OLD.nro_envio AND tramo > OLD.tramo) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'El envío sigue en otro viaje después de este: primero quitá el tramo siguiente.';
    END IF;
END$$

DELIMITER ;

-- =====================================================================================
-- PERMISOS: recrear una rutina borra sus GRANT EXECUTE. Se vuelven a dar los mismos que había.
-- (rol_admin hereda de rol_operador.) En una instalación nueva los da configurar_cuentas.php.
-- Las rutinas que solo se usan DENTRO de otras rutinas, triggers o vistas no necesitan GRANT
-- (esas corren con los permisos de su DEFINER, root): funcion_carga_viaje_bloqueando,
-- funcion_minutos_sesion, procedimiento_auditar y los procedimiento_validar_*.
-- =====================================================================================
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_iniciar_sesion           TO rol_login;
GRANT EXECUTE ON FUNCTION  logitrack.funcion_carga_viaje                    TO rol_operador;
GRANT EXECUTE ON FUNCTION  logitrack.funcion_envio_terminado                TO rol_operador;
GRANT EXECUTE ON FUNCTION  logitrack.funcion_licencia_maneja_especial       TO rol_operador;
GRANT EXECUTE ON FUNCTION  logitrack.funcion_sesion_activa                  TO rol_operador;
GRANT EXECUTE ON FUNCTION  logitrack.funcion_ultimo_estado                  TO rol_operador;
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_asignar_envio_a_viaje    TO rol_operador;
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_buscar_rutas             TO rol_operador;
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_cerrar_sesion            TO rol_operador;
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_cerrar_sesiones_vencidas TO rol_operador;
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_cerrar_viaje             TO rol_operador;
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_crear_envio              TO rol_operador;
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_registrar_estado_envio   TO rol_operador;
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_resumen_por_sucursal     TO rol_operador;


-- =====================================================================================
-- VISTAS
-- =====================================================================================

-- -------------------------------------------------------------------------------------
-- vista_sucursal_ubicacion (006)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_sucursal_ubicacion AS
-- << LA USAN: procedimiento_buscar_rutas, procedimiento_resumen_por_sucursal, vista_envios_detalle,
--      vista_historial_completo, vista_envios_pendientes, vista_viajes_en_curso,
--      vista_viajes_programados, api/catalogos.php, modelos/Sucursal.php, modelos/Viaje.php,
--      modelos/ViajeEnvio.php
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
-- >> USA vista_sucursal_ubicacion: sucursal con localidad y provincia ("Sucursal X (Provincia)")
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
-- >> USA vista_sucursal_ubicacion: sucursal con localidad y provincia ("Sucursal X (Provincia)")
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
-- >> USA vista_sucursal_ubicacion: sucursal con localidad y provincia ("Sucursal X (Provincia)")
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
-- >> USA vista_envios_pendientes: envíos activos cuyo último estado no es final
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
    -- >> USA funcion_carga_viaje: kg que lleva el viaje (sin bloquear)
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
-- >> USA vista_sucursal_ubicacion: sucursal con localidad y provincia ("Sucursal X (Provincia)")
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
    -- >> USA funcion_carga_viaje: kg que lleva el viaje (sin bloquear)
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
-- >> USA vista_sucursal_ubicacion: sucursal con localidad y provincia ("Sucursal X (Provincia)")
JOIN vista_sucursal_ubicacion so ON so.sucursal_cod     = v.sucursal_origen_cod
JOIN vista_sucursal_ubicacion sd ON sd.sucursal_cod     = v.sucursal_destino_cod
WHERE v.fecha_llegada IS NULL
  AND v.fecha_salida > NOW();       -- todavía no salió


-- -------------------------------------------------------------------------------------
-- vista_clientes_con_envios (014)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE ALGORITHM=UNDEFINED DEFINER=`root`@`localhost` SQL SECURITY DEFINER
VIEW vista_clientes_con_envios AS
-- << LA USAN: modelos/Tablero.php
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
  -- >> USA funcion_minutos_sesion: minutos sin uso hasta que vence una sesión (30)
  AND s.ultimo_acceso >= NOW() - INTERVAL funcion_minutos_sesion() MINUTE;  -- y no venció
