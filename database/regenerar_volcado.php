<?php
/*
 * QUÉ ES:  regenera el volcado database/logitrack.sql (mysqldump) y le agrega al final las vistas
 * con su formato y sus comentarios. Se corre después de cada script nuevo de database/cambios/.
 *
 *     C:\xampp\php\php database\regenerar_volcado.php
 *
 * Pide la contraseña de root (Enter si no tiene). También se puede pasar en la variable de
 * entorno LOGITRACK_ROOT_CLAVE, o pasar como argumento un archivo .cnf de MySQL con
 * user= y password= (por ejemplo: php database\regenerar_volcado.php C:\ruta\root.cnf).
 *
 * Por qué hace falta (cambio 024): MariaDB guarda dos textos de cada vista, en su archivo .frm:
 *   - query=   el SELECT reescrito, en una sola línea. Es el que usa mysqldump.
 *   - source=  el texto tal cual se escribió, con formato y comentarios.
 * Si el volcado solo trae query=, al importarlo en otra PC las vistas quedan en una línea.
 * Por eso este script, después del mysqldump, agrega un CREATE OR REPLACE VIEW por vista con el
 * texto de source=. El SELECT es el mismo: solo cambia cómo se lee.
 *
 *  1. mysqldump --single-transaction --routines --triggers --databases logitrack.
 *  2. Por cada vista: lee source= de su .frm (en la carpeta de datos de MariaDB) y la agrega al
 *     final del volcado con su ALGORITHM, DEFINER y SQL SECURITY (de information_schema.VIEWS).
 */
if (PHP_SAPI !== 'cli') {
    http_response_code(403);
    exit('Solo por consola.');
}

const BASE     = 'logitrack';
const MYSQLDUMP = 'C:\\xampp\\mysql\\bin\\mysqldump.exe';   // CAMBIAR: si XAMPP está en otra carpeta
$volcado = __DIR__ . DIRECTORY_SEPARATOR . 'logitrack.sql';

// --- Credenciales de root ----------------------------------------------------------------
$cnf = $argv[1] ?? null;
$usuario = 'root';
if ($cnf !== null) {
    if (!is_file($cnf)) { fwrite(STDERR, "No existe $cnf\n"); exit(1); }
    // Se lee a mano (parse_ini_file no acepta los comentarios con # que admite MySQL).
    $sec = [];
    foreach (file($cnf, FILE_IGNORE_NEW_LINES) as $linea) {
        if (preg_match('/^\s*(user|password)\s*=\s*(.*?)\s*$/', $linea, $m)) {
            $sec[$m[1]] = trim($m[2], "\"'");
        }
    }
    $usuario = $sec['user'] ?? 'root';
    $clave   = $sec['password'] ?? '';
    $cnfTemporal = null;
} else {
    $clave = getenv('LOGITRACK_ROOT_CLAVE');
    if ($clave === false) {
        echo 'Contraseña de root de MariaDB (Enter si no tiene): ';
        $clave = trim((string)fgets(STDIN));
    }
    // La clave va en un .cnf temporal y no en la línea de comandos (ahí la vería cualquiera
    // que liste los procesos). Se borra al terminar.
    $cnfTemporal = tempnam(sys_get_temp_dir(), 'lt');
    file_put_contents($cnfTemporal, "[client]\nuser=root\npassword=\"" . addcslashes($clave, "\"\\") . "\"\n");
    $cnf = $cnfTemporal;
}

try {
    $pdo = new PDO('mysql:host=localhost;dbname=' . BASE . ';charset=utf8mb4', $usuario, $clave,
                   [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
} catch (PDOException $e) {
    fwrite(STDERR, "No se pudo conectar como root: {$e->getMessage()}\n");
    if ($cnfTemporal) unlink($cnfTemporal);
    exit(1);
}

// --- 1) mysqldump --------------------------------------------------------------------------
// --defaults-extra-file tiene que ser la PRIMERA opción (si no, mysqldump no la reconoce).
$comando = escapeshellarg(MYSQLDUMP)
    . ' --defaults-extra-file=' . escapeshellarg($cnf)
    . ' --default-character-set=utf8mb4 --single-transaction --routines --triggers'
    . ' --databases ' . BASE . ' --result-file=' . escapeshellarg($volcado);
exec($comando . ' 2>&1', $salida, $codigo);
if ($cnfTemporal) unlink($cnfTemporal);
if ($codigo !== 0) {
    fwrite(STDERR, "mysqldump falló:\n" . implode("\n", $salida) . "\n");
    exit(1);
}
echo "  Volcado generado: $volcado\n";

// --- 2) Vistas con formato -----------------------------------------------------------------
$carpetaDatos = rtrim($pdo->query('SELECT @@datadir')->fetchColumn(), '\\/') . DIRECTORY_SEPARATOR . BASE;
$vistas = $pdo->query("SELECT TABLE_NAME, ALGORITHM, DEFINER, SECURITY_TYPE
                         FROM information_schema.VIEWS
                        WHERE TABLE_SCHEMA = '" . BASE . "'
                        ORDER BY TABLE_NAME")->fetchAll(PDO::FETCH_ASSOC);

$bloque = "\n-- =====================================================================================\n"
        . "-- Vistas con formato y comentarios (agregado por database/regenerar_volcado.php)\n"
        . "-- Mismo SELECT que arriba: mysqldump escribe cada vista en una línea; acá se vuelven a\n"
        . "-- crear con el texto original, para que se puedan leer (ver database/cambios/024).\n"
        . "-- =====================================================================================\n"
        . "USE `" . BASE . "`;\n"
        . "SET NAMES utf8mb4;\n";

foreach ($vistas as $v) {
    $frm = file_get_contents($carpetaDatos . DIRECTORY_SEPARATOR . $v['TABLE_NAME'] . '.frm');
    if ($frm === false || !preg_match('/^source=(.*)$/m', $frm, $m)) {
        fwrite(STDERR, "No se pudo leer el texto original de {$v['TABLE_NAME']}\n");
        exit(1);
    }
    // En el .frm el texto está escapado (\n, \', \\ ...): se vuelve al original.
    $texto = strtr($m[1], ['\\n' => "\n", '\\r' => "\r", '\\t' => "\t", "\\'" => "'",
                           '\\"' => '"', '\\0' => "\0", '\\\\' => '\\']);
    [$defUsuario, $defHost] = explode('@', $v['DEFINER'], 2);
    $bloque .= "\nCREATE OR REPLACE ALGORITHM={$v['ALGORITHM']} DEFINER=`$defUsuario`@`$defHost`"
             . " SQL SECURITY {$v['SECURITY_TYPE']}\nVIEW `{$v['TABLE_NAME']}` AS\n"
             . rtrim($texto)
             // El ';' en otra línea: si el texto termina en un comentario "--", lo taparía.
             . "\n;\n";
}
file_put_contents($volcado, $bloque, FILE_APPEND);
echo '  Vistas con formato agregadas: ' . count($vistas) . ".\n";
