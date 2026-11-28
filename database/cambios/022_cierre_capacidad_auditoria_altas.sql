-- =====================================================================================
-- 022 - Cerrar viaje por un solo camino, capacidad al cambiar el peso, auditoría de altas
-- =====================================================================================
-- QUÉ:
--   1. La llegada real de un viaje se carga SOLO con "Cerrar viaje" (procedimiento_cerrar_viaje).
--      trigger_before_update_viaje rechaza cargar o cambiar fecha_llegada si no viene del
--      procedimiento (marca @cerrando_viaje = 1, que pone el procedimiento y saca al terminar).
--      Una llegada ya cargada NO se corrige. Se puede solo en modo mantenimiento (@mantenimiento = 1).
--      El formulario de Viajes deja de tener el campo "Llegada" (PHP: validaciones, Viaje.php).
--   2. trigger_before_update_envio: si sube el peso de un envío que está en un viaje, revisa
--      que el viaje siga teniendo lugar (bloquea el viaje con FOR UPDATE y lee la carga con
--      funcion_carga_viaje_bloqueando, igual que al asignar).
--   3. "Peso > 0" queda solo en el CHECK ck_peso_positivo: se saca de los triggers de envío
--      (el PHP ya traduce el CHECK en mensaje_check()).
--   4. Auditoría de altas: auditoria.operacion admite 'INSERT'. trigger_after_insert_envio
--      (además del RECIBIDO) y los triggers nuevos trigger_after_insert_viaje y
--      trigger_after_insert_usuario dejan una fila con un resumen (campo '*').
--
-- POR QUÉ (repaso de la base, 27/11/2026, sección "Lo que no cierra"):
--   1. Había dos caminos para cerrar un viaje: el formulario dejaba poner la llegada y el viaje
--      quedaba cerrado SIN que sus envíos recibieran "En sucursal" (eso lo hace solo el
--      procedimiento). Corregir una llegada ya cargada dejaría el viaje y el historial (inmutable)
--      con fechas distintas: por eso no se corrige (decisión del usuario).
--      El alta de un viaje con llegada se sigue aceptando en la base (cargas históricas, p. ej. un
--      script de datos): un viaje cerrado no puede recibir envíos (trigger de viaje_envio), así
--      que no deja envíos sin historial. La app ya no lo ofrece.
--      @cerrando_viaje, como @mantenimiento, es una variable de la conexión: evita errores, no
--      reemplaza a los permisos.
--   2. Un envío de 10 kg en una moto de 50 kg podía pasar a 500 kg: la capacidad solo se
--      controlaba al asignar. Hoy no hay viajes sobrecargados desde 2025 (los 667 de 2024 son los
--      datos al azar viejos; bajar el peso siempre se permite).
--   3. Regla "una regla, un lugar" (020): estaba en el CHECK y en dos triggers.
--   4. La auditoría registraba cambios y bajas, no quién creó un envío, un viaje o un usuario.
--
-- PERMISOS: se recrea procedimiento_cerrar_viaje (DROP borra su GRANT): se vuelve a dar abajo.
--   configurar_cuentas.php no cambia: el 016 lo da por nombre.
-- =====================================================================================

-- ---------------------------------------------------------------------------------------
-- 4a. Auditoría: la operación INSERT.
-- ---------------------------------------------------------------------------------------
ALTER TABLE auditoria MODIFY operacion ENUM('INSERT', 'UPDATE', 'DELETE') NOT NULL;

DELIMITER $$

-- ---------------------------------------------------------------------------------------
-- 1a. Cerrar viaje: marca @cerrando_viaje mientras carga la llegada.
-- ---------------------------------------------------------------------------------------
DROP PROCEDURE IF EXISTS procedimiento_cerrar_viaje$$
CREATE PROCEDURE procedimiento_cerrar_viaje(IN p_viaje_id INT, IN p_fecha_llegada DATETIME,
                                            OUT p_envios_actualizados INT)
BEGIN
    DECLARE v_existe   TINYINT DEFAULT 0;
    DECLARE v_salida, v_llegada DATETIME;
    DECLARE v_destino  VARCHAR(10);
    DECLARE v_mensaje  VARCHAR(255);

    -- Si algo falla: se deshace todo (viaje y estados) y el error sigue hasta la app.
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        SET @cerrando_viaje = NULL;
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_fecha_llegada IS NULL THEN
        SET p_fecha_llegada = NOW();
    END IF;

    START TRANSACTION;

    -- Bloquea el viaje: nadie lo cierra ni le asigna envíos mientras tanto.
    SELECT 1, fecha_salida, fecha_llegada, sucursal_destino_cod
      INTO v_existe, v_salida, v_llegada, v_destino
      FROM viaje WHERE viaje_id = p_viaje_id
       FOR UPDATE;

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

    -- La llegada: el trigger de viaje solo la acepta con esta marca (único camino para cerrar).
    SET @cerrando_viaje = 1;
    UPDATE viaje SET fecha_llegada = p_fecha_llegada WHERE viaje_id = p_viaje_id;
    SET @cerrando_viaje = NULL;

    -- Cada envío no terminado queda "En sucursal" en el destino del viaje (llegó a destino o
    -- está en la sucursal del trasbordo).
    INSERT INTO historial_estado (nro_envio, sucursal_cod, estado, fecha_hora, observacion)
    SELECT x.nro_envio, v_destino, 'EN_SUCURSAL', p_fecha_llegada,
           CONCAT(IF(e.sucursal_dest_cod = v_destino, 'Llegó a la sucursal de destino en el viaje ',
                                                       'Trasbordo: llegó en el viaje '), p_viaje_id)
      FROM viaje_envio x
      JOIN envio e ON e.nro_envio = x.nro_envio
     WHERE x.viaje_id = p_viaje_id
       AND funcion_envio_terminado(x.nro_envio) = 0;

    SET p_envios_actualizados = ROW_COUNT();

    COMMIT;
END$$

-- ---------------------------------------------------------------------------------------
-- 1b. Viaje: la llegada solo por el procedimiento; una llegada cargada no se corrige.
--     El resto es igual al 017.
-- ---------------------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trigger_before_update_viaje$$
CREATE TRIGGER trigger_before_update_viaje
BEFORE UPDATE ON viaje
FOR EACH ROW
BEGIN
    DECLARE v_capacidad DECIMAL(10,2);

    -- CAMBIAR: quién puede cargar la llegada (hoy: solo procedimiento_cerrar_viaje).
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

    IF NEW.fecha_llegada IS NOT NULL AND NEW.fecha_llegada <= NEW.fecha_salida THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha de llegada debe ser posterior a la fecha de salida';
    END IF;
    IF NEW.fecha_llegada IS NOT NULL AND NEW.fecha_llegada > NOW()
       AND (OLD.fecha_llegada IS NULL OR NEW.fecha_llegada <> OLD.fecha_llegada) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La llegada real no puede estar en el futuro.';
    END IF;

    -- Recursos: solo si cambian el vehículo, el chofer o el día.
    IF NEW.vehiculo_patente <> OLD.vehiculo_patente OR NEW.chofer_legajo <> OLD.chofer_legajo
       OR DATE(NEW.fecha_salida) <> DATE(OLD.fecha_salida) THEN
        CALL procedimiento_validar_recursos_viaje(NEW.viaje_id, NEW.fecha_salida, NEW.vehiculo_patente, NEW.chofer_legajo);
    END IF;

    -- Trasbordos: el cambio de ruta o de horario no puede romper un trasbordo.
    IF NEW.fecha_salida <> OLD.fecha_salida OR NEW.sucursal_origen_cod <> OLD.sucursal_origen_cod
       OR NEW.sucursal_destino_cod <> OLD.sucursal_destino_cod THEN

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

    -- Vehículo nuevo: tiene que tener lugar para la carga (lectura con bloqueo, 017).
    IF NEW.vehiculo_patente <> OLD.vehiculo_patente THEN
        SELECT tv.tipo_veh_capacidad_kg INTO v_capacidad
          FROM vehiculo ve JOIN tipo_vehiculo tv ON tv.tipo_veh_cod = ve.tipo_veh_cod
         WHERE ve.vehiculo_patente = NEW.vehiculo_patente;
        IF funcion_carga_viaje_bloqueando(NEW.viaje_id) > v_capacidad THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'El vehículo nuevo no tiene capacidad para la carga que ya lleva el viaje.';
        END IF;
    END IF;
END$$

-- ---------------------------------------------------------------------------------------
-- 3. Envío (alta): sin "peso > 0" (queda en el CHECK ck_peso_positivo).
-- ---------------------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trigger_before_insert_envio$$
CREATE TRIGGER trigger_before_insert_envio
BEFORE INSERT ON envio
FOR EACH ROW
BEGIN
    IF NEW.fecha_envio > CURDATE() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'La fecha del envío no puede ser futura.';
    END IF;
    CALL procedimiento_validar_direccion_envio(NEW.direccion_entrega_id, NEW.destinatario_dni);
END$$

-- ---------------------------------------------------------------------------------------
-- 2 y 3. Envío (cambio): capacidad si sube el peso; sin "peso > 0" (CHECK).
-- ---------------------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trigger_before_update_envio$$
CREATE TRIGGER trigger_before_update_envio
BEFORE UPDATE ON envio
FOR EACH ROW
BEGIN
    DECLARE v_primer_estado DATETIME;
    DECLARE v_viaje INT;
    DECLARE v_libre DECIMAL(10,2);
    DECLARE v_mensaje VARCHAR(255);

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

    -- CAMBIAR: control de capacidad al cambiar el peso (hoy: en todos los viajes del envío).
    -- Bajar el peso siempre entra. Si sube: primero se bloquean sus viajes (FOR UPDATE, el mismo
    -- bloqueo que usa la asignación) y después se lee la carga con bloqueo.
    IF NEW.peso_kg > OLD.peso_kg THEN
        SELECT COUNT(*) INTO v_viaje
          FROM viaje
         WHERE viaje_id IN (SELECT viaje_id FROM viaje_envio WHERE nro_envio = NEW.nro_envio)
           FOR UPDATE;

        SET v_viaje = NULL;
        SELECT x.viaje_id,
               tv.tipo_veh_capacidad_kg - (funcion_carga_viaje_bloqueando(x.viaje_id) - OLD.peso_kg)
          INTO v_viaje, v_libre
          FROM viaje_envio x
          JOIN viaje v          ON v.viaje_id          = x.viaje_id
          JOIN vehiculo ve      ON ve.vehiculo_patente = v.vehiculo_patente
          JOIN tipo_vehiculo tv ON tv.tipo_veh_cod     = ve.tipo_veh_cod
         WHERE x.nro_envio = NEW.nro_envio
           AND funcion_carga_viaje_bloqueando(x.viaje_id) - OLD.peso_kg + NEW.peso_kg > tv.tipo_veh_capacidad_kg
         LIMIT 1;

        IF v_viaje IS NOT NULL THEN
            SET v_mensaje = CONCAT('El envío ', NEW.nro_envio, ' va en el viaje ', v_viaje, ': para este envío quedan ',
                                   FORMAT(GREATEST(v_libre, 0), 2, 'es_AR'), ' kg y el peso nuevo es ',
                                   FORMAT(NEW.peso_kg, 2, 'es_AR'), ' kg.');
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_mensaje;
        END IF;
    END IF;

    IF NEW.direccion_entrega_id <> OLD.direccion_entrega_id OR NEW.destinatario_dni <> OLD.destinatario_dni THEN
        CALL procedimiento_validar_direccion_envio(NEW.direccion_entrega_id, NEW.destinatario_dni);
    END IF;
END$$

-- ---------------------------------------------------------------------------------------
-- 4b. Altas auditadas: envío (además del RECIBIDO), viaje y usuario.
-- ---------------------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trigger_after_insert_envio$$
CREATE TRIGGER trigger_after_insert_envio
AFTER INSERT ON envio
FOR EACH ROW
BEGIN
    INSERT INTO historial_estado (nro_envio, sucursal_cod, estado, fecha_hora, observacion)
    VALUES (NEW.nro_envio, NEW.sucursal_orig_cod, 'RECIBIDO', NOW(),
            'Estado inicial registrado automáticamente por trigger');

    CALL procedimiento_auditar('envio', NEW.nro_envio, 'INSERT', '*', NULL,
         CONCAT('Fecha ', DATE_FORMAT(NEW.fecha_envio, '%d/%m/%Y'), ', ', NEW.peso_kg, ' kg, ',
                NEW.sucursal_orig_cod, ' -> ', NEW.sucursal_dest_cod,
                ', remitente ', NEW.remitente_dni, ', destinatario ', NEW.destinatario_dni));
END$$

DROP TRIGGER IF EXISTS trigger_after_insert_viaje$$
CREATE TRIGGER trigger_after_insert_viaje
AFTER INSERT ON viaje
FOR EACH ROW
BEGIN
    CALL procedimiento_auditar('viaje', NEW.viaje_id, 'INSERT', '*', NULL,
         CONCAT('Salida ', DATE_FORMAT(NEW.fecha_salida, '%d/%m/%Y %H:%i'), ', ', NEW.sucursal_origen_cod, ' -> ',
                NEW.sucursal_destino_cod, ', vehículo ', NEW.vehiculo_patente, ', chofer ', NEW.chofer_legajo));
END$$

DROP TRIGGER IF EXISTS trigger_after_insert_usuario$$
CREATE TRIGGER trigger_after_insert_usuario
AFTER INSERT ON usuario
FOR EACH ROW
BEGIN
    -- La contraseña nunca se guarda en la auditoría.
    CALL procedimiento_auditar('usuario', NEW.usuario_id, 'INSERT', '*', NULL,
         CONCAT('Usuario ', NEW.username, ', rol ', NEW.rol));
END$$

DELIMITER ;

-- El DROP PROCEDURE borró su permiso.
GRANT EXECUTE ON PROCEDURE logitrack.procedimiento_cerrar_viaje TO rol_operador;

-- Control: los triggers de las tres tablas.
SELECT EVENT_OBJECT_TABLE AS tabla, TRIGGER_NAME AS trig, ACTION_TIMING AS cuando, EVENT_MANIPULATION AS evento
  FROM information_schema.TRIGGERS
 WHERE TRIGGER_SCHEMA = 'logitrack' AND EVENT_OBJECT_TABLE IN ('envio', 'viaje', 'usuario')
 ORDER BY 1, 2;
