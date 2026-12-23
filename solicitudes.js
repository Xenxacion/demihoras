const Solicitudes = (() => {
    const numero = (v) => Number.isFinite(Number(v)) ? Number(v) : 0;

    function totales(filas) {
        const suma = (campo) => filas.reduce((total, fila) =>
            total + Math.round(numero(fila[campo]) * 100), 0) / 100;
        return { horas: suma("horas"), gastos: suma("gastos"), adelantos: suma("adelanto") };
    }

    function celda(valor) {
        if (typeof valor === "number") return String(valor).replace(".", ",");
        let texto = String(valor ?? "");
        // Los campos escritos por usuarios siempre se exportan como texto.
        if (/^\s*[=+@-]/u.test(texto)) texto = "'" + texto;
        return '"' + texto.replaceAll('"', '""') + '"';
    }

    function csv(filas) {
        const columnas = ["Fecha", "Empleado", "Jornada", "Inicio", "Fin", "Horas",
            "Descripción", "Gastos", "Detalle de gastos", "Adelanto", "Bono", "Estado"];
        const datos = filas.map((r) => [
            r.fecha, r.empleado_email, r.tipo, r.hora_inicio, r.hora_fin, numero(r.horas),
            r.descripcion, numero(r.gastos), r.detalle, numero(r.adelanto), r.bono, r.estado,
        ]);
        return "\uFEFF" + [columnas, ...datos].map((fila) =>
            fila.map(celda).join(";")).join("\r\n") + "\r\n";
    }

    return { csv, totales };
})();

if (typeof module !== "undefined") module.exports = Solicitudes;
