-- =====================================================================================
-- 025 - Se borran los datos de prueba de 2024 (generados al azar, sin las reglas)
-- =====================================================================================
-- QUÉ:
--   Se borran los 8.000 envíos y los 3.000 viajes de 2024, con todo lo que depende de ellos:
--   asignaciones (viaje_envio), estados (historial_estado) e incidentes. Clientes,
--   direcciones, choferes, vehículos, sucursales y catálogos NO se tocan.
--
-- POR QUÉ (pedido del usuario, 28/11/2026):
--   Esos datos se generaron al azar antes de que existieran las reglas de la base, y no las
--   cumplen: 3.142 envíos van en 3 a 9 viajes que no forman un recorrido (el envío 1 tenía 5
--   "tramos": el primero ya llegaba a su destino y los otros salían de sucursales
--   cualquiera), hay estados anteriores a la fecha del envío, 604 viajes con la licencia
--   equivocada, etc. El número de tramo lo puso el 007 ordenando por fecha, no era real.
--   No servían para explicar nada: había que aclarar siempre "eso es viejo, no cumple".
--   En su lugar, database/pruebas/datos_de_hoy.php genera 90 días de historia + la semana que
--   viene, todo por los procedimientos y triggers (datos que sí cumplen las reglas).
--
-- CÓMO:
--   - @mantenimiento = 1: el historial es inmutable; solo así se puede borrar.
--   - viaje_envio de tramo más alto a más bajo (ORDER BY tramo DESC): el trigger no deja
--     quitar un tramo si queda otro posterior.
--   - viaje al final: el trigger no deja borrar un viaje con envíos asignados.
--   - El borrado de viajes deja filas en auditoria (trigger_after_delete_viaje): se borran,
--     es una limpieza de datos de prueba, no un cambio hecho por un usuario.
--   - Ningún envío de 2024 está en un viaje de 2025+ ni al revés (comprobado: 0 filas).
-- =====================================================================================

SET @mantenimiento = 1;
SET @usuario_app = 'limpieza_025';

START TRANSACTION;

DELETE FROM viaje_envio
 WHERE nro_envio IN (SELECT nro_envio FROM envio WHERE fecha_envio < '2025-01-01')
 ORDER BY tramo DESC;

DELETE FROM incidente
 WHERE viaje_id IN (SELECT viaje_id FROM viaje WHERE fecha_salida < '2025-01-01');

DELETE FROM historial_estado
 WHERE nro_envio IN (SELECT nro_envio FROM envio WHERE fecha_envio < '2025-01-01');

DELETE FROM envio WHERE fecha_envio < '2025-01-01';

DELETE FROM viaje WHERE fecha_salida < '2025-01-01';

DELETE FROM auditoria WHERE usuario = 'limpieza_025';

COMMIT;

SET @mantenimiento = NULL;
SET @usuario_app = NULL;

-- Control: tiene que dar 0 y 0.
SELECT (SELECT COUNT(*) FROM envio WHERE fecha_envio < '2025-01-01')  AS envios_2024,
       (SELECT COUNT(*) FROM viaje WHERE fecha_salida < '2025-01-01') AS viajes_2024;
