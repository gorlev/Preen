// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The texts of the sample data in the app's languages, so that a screenshot
/// can be read by whoever looks at it. Release builds leave them out.
enum SampleText {
    static func of(_ english: String) -> String {
        #if DEBUG
        guard let index = ["tr", "de", "es", "fr"].firstIndex(of: language) else { return english }
        return texts[english]?[index] ?? english
        #else
        return english
        #endif
    }

    #if DEBUG
    private static let language = Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) } ?? "en"

    private static let texts: [String: [String]] = [
        "Example Source": [
            "Örnek Kaynak",
            "Beispielquelle",
            "Fuente de ejemplo",
            "Source d’exemple",
        ],
        "Utilities": [
            "Araçlar",
            "Dienstprogramme",
            "Utilidades",
            "Utilitaires",
        ],
        "Living Room": [
            "Oturma Odası",
            "Wohnzimmer",
            "Salón",
            "Salon",
        ],
        "Sample apps for trying out Preen": [
            "Preen'i denemek için örnek uygulamalar",
            "Beispiel-Apps zum Ausprobieren von Preen",
            "Apps de ejemplo para probar Preen",
            "Des apps d’exemple pour essayer Preen",
        ],
        "A small collection of made-up apps. Nothing here is real; it only shows how a source page looks with a subtitle, featured apps and news.": [
            "Uydurma uygulamalardan küçük bir derleme. Hiçbiri gerçek değil; yalnızca bir kaynak sayfasının alt başlık, öne çıkanlar ve haberlerle nasıl göründüğünü gösterir.",
            "Eine kleine Sammlung erfundener Apps. Nichts davon ist echt; sie zeigt nur, wie eine Quelle mit Untertitel, empfohlenen Apps und Neuigkeiten aussieht.",
            "Una pequeña colección de apps inventadas. Nada es real; solo muestra cómo se ve una fuente con subtítulo, apps destacadas y noticias.",
            "Une petite collection d’apps inventées. Rien n’est réel : elle montre seulement une page de source avec un sous-titre, des apps en vedette et des actualités.",
        ],
        "Retro games in one place, with controller support, save states and cloud sync.": [
            "Retro oyunlar tek yerde: oyun kumandası desteği, kayıt noktaları ve bulut eşitlemesi.",
            "Retro-Spiele an einem Ort, mit Controllern, Spielständen und Cloud-Abgleich.",
            "Juegos retro en un solo lugar, con mandos, partidas guardadas y sincronización en la nube.",
            "Des jeux rétro au même endroit, avec manettes, sauvegardes et synchronisation dans le cloud.",
        ],
        "Retro games with save states": [
            "Kayıt noktalı retro oyunlar",
            "Retro-Spiele mit Spielständen",
            "Juegos retro con partidas guardadas",
            "Des jeux rétro avec sauvegardes",
        ],
        "Bug fixes and performance improvements.": [
            "Hatalar giderildi, uygulama hızlandı.",
            "Fehler behoben und Leistung verbessert.",
            "Corrección de errores y mejoras de rendimiento.",
            "Corrections de bugs et meilleures performances.",
        ],
        "Finds controllers and other players on your network.": [
            "Ağınızdaki kumandaları ve diğer oyuncuları bulur.",
            "Findet Controller und andere Spieler in Ihrem Netzwerk.",
            "Busca mandos y otros jugadores en tu red.",
            "Trouve les manettes et les autres joueurs sur votre réseau.",
        ],
        "Run small virtual machines on iPhone and iPad.": [
            "iPhone ve iPad'de küçük sanal makineler çalıştırın.",
            "Kleine virtuelle Maschinen auf iPhone und iPad.",
            "Ejecuta pequeñas máquinas virtuales en el iPhone y el iPad.",
            "De petites machines virtuelles sur iPhone et iPad.",
        ],
        "Now runs without JIT.": [
            "Artık JIT olmadan çalışıyor.",
            "Läuft jetzt ohne JIT.",
            "Ahora funciona sin JIT.",
            "Fonctionne désormais sans JIT.",
        ],
        "Play portable console games in high resolution.": [
            "Taşınabilir konsol oyunlarını yüksek çözünürlükte oynayın.",
            "Handheld-Spiele in hoher Auflösung spielen.",
            "Juega a títulos de consola portátil en alta resolución.",
            "Jouez aux jeux de console portable en haute résolution.",
        ],
        "Portable console games": [
            "Taşınabilir konsol oyunları",
            "Handheld-Spiele",
            "Juegos de consola portátil",
            "Jeux de console portable",
        ],
        "Pixel Arcade 1.6 is here": [
            "Pixel Arcade 1.6 çıktı",
            "Pixel Arcade 1.6 ist da",
            "Ya está aquí Pixel Arcade 1.6",
            "Pixel Arcade 1.6 est là",
        ],
        "Controller support and cloud sync for every game.": [
            "Her oyunda kumanda desteği ve bulut eşitlemesi.",
            "Controller und Cloud-Abgleich für jedes Spiel.",
            "Mandos y sincronización en la nube en todos los juegos.",
            "Manettes et synchronisation dans le cloud pour tous les jeux.",
        ],
        "Workbench runs without JIT": [
            "Workbench JIT olmadan çalışıyor",
            "Workbench läuft ohne JIT",
            "Workbench funciona sin JIT",
            "Workbench fonctionne sans JIT",
        ],
        "Small virtual machines now start on any device.": [
            "Küçük sanal makineler artık her cihazda açılıyor.",
            "Kleine virtuelle Maschinen starten jetzt auf jedem Gerät.",
            "Las máquinas virtuales pequeñas ya se abren en cualquier dispositivo.",
            "Les petites machines virtuelles démarrent sur tous les appareils.",
        ],
        "Welcome to the source": [
            "Kaynağa hoş geldiniz",
            "Willkommen bei dieser Quelle",
            "Te damos la bienvenida a la fuente",
            "Bienvenue dans la source",
        ],
        "A capable file manager.": [
            "Yetenekli bir dosya yöneticisi.",
            "Ein vielseitiger Dateimanager.",
            "Un gestor de archivos muy completo.",
            "Un gestionnaire de fichiers complet.",
        ],
        "A pocket synthesizer.": [
            "Cebinizde bir synthesizer.",
            "Ein Synthesizer für die Hosentasche.",
            "Un sintetizador de bolsillo.",
            "Un synthétiseur de poche.",
        ],
        "Example Tweaks": [
            "Örnek Tweak'ler",
            "Beispiel-Tweaks",
            "Tweaks de ejemplo",
            "Tweaks d’exemple",
        ],
        "Sample repository": [
            "Örnek depo",
            "Beispiel-Repository",
            "Repositorio de ejemplo",
            "Dépôt d’exemple",
        ],
    ]
    #endif
}
