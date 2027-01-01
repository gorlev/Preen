// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import Foundation

/// The made-up names and texts of the samples in the app's languages, so that a
/// screenshot can be read by whoever looks at it. Not among the app's own
/// texts, which real apps and sources never go through.
enum SampleText {
    private static let language = Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) } ?? "en"

    static func of(_ turkish: String) -> String {
        guard language != "tr", let index = ["en", "de", "es", "fr"].firstIndex(of: language) else { return turkish }
        return texts[turkish]?[index] ?? turkish
    }

    private static let texts: [String: [String]] = [
        "Salon": ["Living Room", "Wohnzimmer", "Salón", "Salon"],
        "Yatak Odası": ["Bedroom", "Schlafzimmer", "Dormitorio", "Chambre"],
        "Örnek Kaynak": [
            "Sample Source",
            "Beispielquelle",
            "Fuente de ejemplo",
            "Source d’exemple",
        ],
        "Açık Uygulamalar": [
            "Open Apps",
            "Offene Apps",
            "Apps abiertas",
            "Apps libres",
        ],
        "Film Rafı": [
            "Film Shelf",
            "Filmregal",
            "Estante de cine",
            "Ciné-thèque",
        ],
        "Not Defteri": [
            "Notebook",
            "Notizbuch",
            "Cuaderno",
            "Carnet",
        ],
        "Gökyüzü": [
            "Night Sky",
            "Nachthimmel",
            "Cielo nocturno",
            "Ciel étoilé",
        ],
        "Satranç": [
            "Chess",
            "Schach",
            "Ajedrez",
            "Échecs",
        ],
        "Podcast Kutusu": [
            "Podcast Box",
            "Podcast-Box",
            "Caja de pódcast",
            "Boîte à podcasts",
        ],
        "Koşu Günlüğü": [
            "Running Log",
            "Lauftagebuch",
            "Diario de carreras",
            "Journal de course",
        ],
        "İzlediklerinizi tek yerde tutun": [
            "Everything you watch in one place",
            "Alles, was Sie sehen, an einem Ort",
            "Todo lo que ves, en un solo lugar",
            "Tout ce que vous regardez, au même endroit",
        ],
        "Hızlı ve sade notlar": [
            "Quick, simple notes",
            "Schnelle, einfache Notizen",
            "Notas rápidas y sencillas",
            "Des notes rapides et simples",
        ],
        "Bu gece hangi yıldızlar var": [
            "See which stars are out tonight",
            "Welche Sterne heute zu sehen sind",
            "Qué estrellas se ven esta noche",
            "Les étoiles visibles ce soir",
        ],
        "Arkadaşınızla ya da tek başınıza": [
            "With a friend or on your own",
            "Zu zweit oder allein",
            "Con amigos o a solas",
            "À deux ou en solo",
        ],
        "Bölümleri çevrimdışı dinleyin": [
            "Listen to episodes offline",
            "Folgen offline hören",
            "Escucha episodios sin conexión",
            "Écoutez les épisodes hors ligne",
        ],
        "Rotalar ve tempolar": [
            "Routes and paces",
            "Strecken und Tempo",
            "Rutas y ritmos",
            "Parcours et allures",
        ],
        "Küçük, açık kaynaklı uygulamalar": [
            "Small open-source apps",
            "Kleine Open-Source-Apps",
            "Apps pequeñas de código abierto",
            "Petites apps open source",
        ],
        "Gönüllülerin geliştirdiği uygulamalar. Hepsinin kodu açık, hiçbirinde reklam yok.": [
            "Apps made by volunteers. All of them are open source and free of ads.",
            "Apps von Freiwilligen. Alle sind quelloffen und werbefrei.",
            "Apps creadas por voluntarios. Todas son de código abierto y sin anuncios.",
            "Des apps créées par des bénévoles, toutes open source et sans publicité.",
        ],
        "Film Rafı 2.4 çıktı": [
            "Film Shelf 2.4 is here",
            "Filmregal 2.4 ist da",
            "Ya está aquí Estante de cine 2.4",
            "Ciné-thèque 2.4 est là",
        ],
        "Listeler artık arkadaşlarınızla paylaşılabiliyor.": [
            "You can now share lists with friends.",
            "Listen lassen sich jetzt mit Freunden teilen.",
            "Ahora puedes compartir listas con tus amigos.",
            "Vous pouvez maintenant partager vos listes avec vos amis.",
        ],
        "Kaynak taşınıyor": [
            "The source is moving",
            "Die Quelle zieht um",
            "La fuente se muda",
            "La source déménage",
        ],
        "Yeni adres gelecek ay açılacak. Bir şey yapmanız gerekmez.": [
            "The new address opens next month. You don't need to do anything.",
            "Die neue Adresse gilt ab nächstem Monat. Sie müssen nichts tun.",
            "La nueva dirección estará lista el mes que viene. No tienes que hacer nada.",
            "La nouvelle adresse ouvre le mois prochain. Vous n’avez rien à faire.",
        ],
        "Örnek Geliştirici": [
            "Sample Developer",
            "Beispielentwickler",
            "Desarrollador de ejemplo",
            "Développeur d’exemple",
        ],
        "Klasörler arasında arama eklendi. Büyük notlar daha hızlı açılıyor.": [
            "Search across folders. Large notes open faster.",
            "Suche über alle Ordner. Große Notizen öffnen sich schneller.",
            "Búsqueda en todas las carpetas. Las notas grandes se abren más rápido.",
            "Recherche dans tous les dossiers. Les longues notes s’ouvrent plus vite.",
        ],
        "Hesap açmanız gerekmez, verileriniz telefonunuzda kalır ve istediğiniz zaman dışa aktarabilirsiniz.": [
            "You don't need an account. Your data stays on your phone and you can export it at any time.",
            "Sie brauchen kein Konto. Ihre Daten bleiben auf dem Telefon und lassen sich jederzeit exportieren.",
            "No necesitas una cuenta. Tus datos se quedan en el teléfono y puedes exportarlos cuando quieras.",
            "Aucun compte n’est nécessaire. Vos données restent sur votre téléphone et vous pouvez les exporter à tout moment.",
        ],
        "Büyük arşivlerde de hızlı çalışır. Koyu görünümü, büyük yazıyı ve VoiceOver'ı destekler. Araç takımı ve kestirmelerle ana ekrandan kullanabilirsiniz. Geri bildirimleriniz için proje sayfasına yazın.": [
            "Stays fast with large collections. Supports Dark Mode, larger text and VoiceOver. Widgets and shortcuts bring it to your Home Screen. Send feedback on the project page.",
            "Auch mit großen Sammlungen schnell. Unterstützt den Dunkelmodus, großen Text und VoiceOver. Widgets und Kurzbefehle bringen die App auf den Home-Bildschirm. Feedback nehmen wir auf der Projektseite entgegen.",
            "Funciona rápido incluso con colecciones grandes. Es compatible con el modo oscuro, el texto grande y VoiceOver. Los widgets y atajos la llevan a la pantalla de inicio. Envía tus comentarios en la página del proyecto.",
            "Reste rapide même avec de grandes collections. Compatible avec le mode sombre, les grands textes et VoiceOver. Widgets et raccourcis l’amènent sur l’écran d’accueil. Envoyez vos remarques sur la page du projet.",
        ],
        "Film Gecesi": [
            "Film Night",
            "Filmabend",
            "Noche de cine",
            "Soirée ciné",
        ],
        "Örnek Dağıtım": [
            "Sample Distribution",
            "Beispiel-Distribution",
            "Distribución de ejemplo",
            "Distribution d’exemple",
        ],
        "Örnek Test": [
            "Sample Test",
            "Beispieltest",
            "Prueba de ejemplo",
            "Test d’exemple",
        ],
        "Örnek": [
            "Sample",
            "Beispiel",
            "Ejemplo",
            "Exemple",
        ],
        "Ad": [
            "Name",
            "Name",
            "Nombre",
            "Nom",
        ],
        "Hava Durumu": [
            "Weather",
            "Wetter",
            "Tiempo",
            "Météo",
        ],
        "Tarif Defteri": [
            "Recipe Book",
            "Rezeptbuch",
            "Recetario",
            "Livre de recettes",
        ],
        "Uzun Yol Arkadaşım: Haritalar ve Rotalar": [
            "Road Trip Companion: Maps and Routes",
            "Reisebegleiter: Karten und Routen",
            "Compañero de viaje: mapas y rutas",
            "Compagnon de route : cartes et itinéraires",
        ],
        "Takvim": [
            "Calendar",
            "Kalender",
            "Calendario",
            "Calendrier",
        ],
        "Sözlük": [
            "Dictionary",
            "Wörterbuch",
            "Diccionario",
            "Dictionnaire",
        ],
        "Radyo": [
            "Radio",
            "Radio",
            "Radio",
            "Radio",
        ],
        "Bütçe": [
            "Budget",
            "Budget",
            "Presupuesto",
            "Budget",
        ],
        "Çeviri": [
            "Translator",
            "Übersetzer",
            "Traductor",
            "Traducteur",
        ],
        "Şirket Uygulaması": [
            "Company App",
            "Firmen-App",
            "App de empresa",
            "App d’entreprise",
        ],
    ]
}
#endif
