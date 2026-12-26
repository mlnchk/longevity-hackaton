/// Жанр улицы. В одну минуту звучит только один. Имена случаев стоят и в `tools/stems/clips.json`.
public enum Genre: Int, CaseIterable, Sendable { case funk, hyperpop, industrialRock, orchestral, garageRock }

/// Что управляет музыкой. Номер режима виден на переключателе.
public enum MusicMode: Int, CaseIterable, Sendable {
    /// Ворота открывают партии, шаг задаёт темп, на шаге тише, на бегу полнее.
    case gates = 1
    /// Только движение: стоишь - пэд, идёшь - лёгкий грув, бежишь - всё. Ворота музыку не трогают.
    case motion
    /// Только маршрут: темп трека родной, ворота добавляют партии по порядку, развилка меняет жанр.
    case route
}
