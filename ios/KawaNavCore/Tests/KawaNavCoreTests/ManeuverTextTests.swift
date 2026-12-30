import XCTest
@testable import KawaNavCore

/// Apple Maps' own sentences with the change of course (degrees) where they apply, taken from real
/// routes in the nine languages, and the arrow they mean.
final class ManeuverTextTests: XCTestCase {

    func testApplesSentences() {
        let real: [(String, Double, Int)] = [
            ("Turn left onto Garmischer Straße", -97, 1),
            ("Turn right toward Fürstenried, Forstenried", 108, 2),
            ("Take exit 4 toward Starnberg", -12, 15),
            ("At the roundabout, take the second exit onto Olympiastraße toward Garmisch-P., Weilheim", 29, 31),
            ("Take a slight right turn to merge onto A9 toward Stuttgart", 18, 6),
            ("Keep right on A92 toward Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Take the exit", -1, 15),
            ("Keep left", 21, 9),
            ("At the roundabout, turn left onto Wartungsallee", 10, 1),
            ("At the roundabout, continue onto Fleming Way toward Marlborough, Cirencester", -38, 0),
            ("Make a U-turn at Olympiastraße", -173, 7),
            ("Turn right", 25, 2),
            ("Turn left onto Rue du Pré de la Salle", 6, 1),
            ("Continue onto Allée des Coquelicots", 19, 0),
            ("Links abbiegen auf Garmischer Straße", -97, 1),
            ("Rechts abbiegen Richtung Fürstenried, Forstenried", 108, 2),
            ("Ausfahrt 4 Richtung Starnberg nehmen", -12, 15),
            ("Den Kreisverkehr an der zweiten Ausfahrt auf Olympiastraße Richtung Garmisch-P., Weilheim verlassen", 29, 31),
            ("Halb rechts abbiegen und auf A9 Richtung Deggendorf, Passau fahren", 18, 6),
            ("Rechts halten auf A92 Richtung Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Die Ausfahrt nehmen", -1, 15),
            ("Links halten", 21, 9),
            ("Am Kreisverkehr links abbiegen auf Wartungsallee", 10, 1),
            ("Am Kreisverkehr weiter auf Fleming Way Richtung Marlborough, Cirencester", -38, 0),
            ("Bei Olympiastraße wenden", -173, 7),
            ("Rechts abbiegen", 25, 2),
            ("Links abbiegen auf Rue du Pré de la Salle", 6, 1),
            ("Weiter auf Allée des Coquelicots", 19, 0),
            ("Gira a sinistra su Garmischer Straße", -97, 1),
            ("Gira a destra verso Fürstenried, Forstenried", 108, 2),
            ("Prendi l’uscita 4 verso Starnberg", -12, 15),
            ("Alla rotonda, prendi la seconda uscita su Olympiastraße verso Garmisch-P., Weilheim", 29, 31),
            ("Gira leggermente a destra per imboccare A9 verso Stuttgart", 18, 6),
            ("Tieni la destra su A92 verso Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Prendi l’uscita", -1, 15),
            ("Tieni la sinistra", 21, 9),
            ("Alla rotonda, gira a sinistra su Wartungsallee", 10, 1),
            ("Alla rotonda, continua su Fleming Way verso Marlborough, Cirencester", -38, 0),
            ("Effettua un’inversione a U a Olympiastraße", -173, 7),
            ("Gira a destra", 25, 2),
            ("Gira a sinistra su Rue du Pré de la Salle", 6, 1),
            ("Continua su Allée des Coquelicots", 19, 0),
            ("Tournez à gauche sur Garmischer Straße", -97, 1),
            ("Tournez à droite vers Fürstenried, Forstenried", 108, 2),
            ("Prenez la sortie 4 vers Starnberg", -12, 15),
            ("Au rond-point, prenez la deuxième sortie sur Olympiastraße vers Garmisch-P., Weilheim", 29, 31),
            ("Tournez légèrement à droite pour rejoindre A9 vers Stuttgart", 18, 6),
            ("Restez à droite sur A92 vers Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Prenez la sortie", -1, 15),
            ("Restez à gauche", 21, 9),
            ("Au rond-point, tournez à gauche sur Wartungsallee", 10, 1),
            ("Au rond-point, continuez sur Fleming Way vers Marlborough, Cirencester", -38, 0),
            ("Faites demi-tour à Olympiastraße", -173, 7),
            ("Tournez à droite", 25, 2),
            ("Tournez à gauche sur Rue du Pré de la Salle", 6, 1),
            ("Continuez sur Allée des Coquelicots", 19, 0),
            ("Gira a la izquierda por Garmischer Straße", -97, 1),
            ("Gira a la derecha en dirección a Fürstenried, Forstenried", 108, 2),
            ("Toma la salida 4 en dirección a Starnberg", -12, 15),
            ("En la rotonda, toma la segunda salida por Olympiastraße en dirección a Garmisch-P., Weilheim", 29, 31),
            ("Toma una curva abierta a la derecha para incorporarte a A9 en dirección a Stuttgart", 18, 6),
            ("Mantente a la derecha por A92 en dirección a Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Toma la salida", -1, 15),
            ("Mantente a la izquierda", 21, 9),
            ("En la rotonda, gira a la izquierda por Wartungsallee", 10, 1),
            ("En la rotonda, continúa por Fleming Way en dirección a Marlborough, Cirencester", -38, 0),
            ("Realiza un cambio de sentido en Olympiastraße", -173, 7),
            ("Gira a la derecha", 25, 2),
            ("Gira a la izquierda por Rue du Pré de la Salle", 6, 1),
            ("Continúa por Allée des Coquelicots", 19, 0),
            ("Ga linksaf naar Garmischer Straße", -97, 1),
            ("Ga rechtsaf richting Fürstenried, Forstenried", 108, 2),
            ("Neem afslag 4 richting Starnberg", -12, 15),
            ("Neem op de rotonde de tweede afslag naar Olympiastraße richting Garmisch-P., Weilheim", 29, 31),
            ("Maak een flauwe bocht naar rechts om in te voegen op de A9 richting Stuttgart", 18, 6),
            ("Houd rechts aan op de A92 richting Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Neem de afslag", -1, 15),
            ("Houd links aan", 21, 9),
            ("Bij de rotonde, ga linksaf naar Wartungsallee", 10, 1),
            ("Bij de rotonde, ga verder naar Fleming Way richting Marlborough, Cirencester", -38, 0),
            ("Keer om bij Olympiastraße", -173, 7),
            ("Ga rechtsaf", 25, 2),
            ("Ga linksaf naar Rue du Pré de la Salle", 6, 1),
            ("Ga verder naar Allée des Coquelicots", 19, 0),
            ("Vire à esquerda para Garmischer Straße", -97, 1),
            ("Vire à direita rumo a Fürstenried, Forstenried", 108, 2),
            ("Pegue a saída 4 rumo a Starnberg", -12, 15),
            ("Na rotatória, pegue a segunda saída para Olympiastraße rumo a Garmisch-P., Weilheim", 29, 31),
            ("Faça uma curva suave à direita para entrar em A9 rumo a Stuttgart", 18, 6),
            ("Mantenha-se à direita na A92 rumo a Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Pegue a saída", -1, 15),
            ("Mantenha-se à esquerda", 21, 9),
            ("Na rotatória, vire à esquerda para Wartungsallee", 10, 1),
            ("Na rotatória, continue em Fleming Way rumo a Marlborough, Cirencester", -38, 0),
            ("Faça um retorno em Olympiastraße", -173, 7),
            ("Vire à direita", 25, 2),
            ("Vire à esquerda para Rue du Pré de la Salle", 6, 1),
            ("Continue em Allée des Coquelicots", 19, 0),
            ("Skręć w lewo w Garmischer Straße", -97, 1),
            ("Skręć w prawo w kierunku Fürstenried, Forstenried", 108, 2),
            ("Użyj zjazdu 4 w kierunku Starnberg", -12, 15),
            ("Opuść rondo drugim zjazdem w Olympiastraße w kierunku Garmisch-P., Weilheim", 29, 31),
            ("Skręć lekko w prawo, aby włączyć się do ruchu na A9 w kierunku Stuttgart", 18, 6),
            ("Trzymaj się prawej na A92 w kierunku Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Użyj zjazdu", -1, 15),
            ("Trzymaj się lewej", 21, 9),
            ("Na rondzie skręć w lewo w Wartungsallee", 10, 1),
            ("Na rondzie kontynuuj: Fleming Way w kierunku Marlborough, Cirencester", -38, 0),
            ("Zawróć na skrzyżowaniu Olympiastraße", -173, 7),
            ("Skręć w prawo", 25, 2),
            ("Skręć w lewo w Rue du Pré de la Salle", 6, 1),
            ("Kontynuuj: Allée des Coquelicots", 19, 0),
            ("Sväng vänster till Garmischer Straße", -97, 1),
            ("Sväng höger mot Fürstenried, Forstenried", 108, 2),
            ("Ta avfart 4 mot Starnberg", -12, 15),
            ("Ta den andra avfarten i rondellen till Olympiastraße mot Garmisch-P., Weilheim", 29, 31),
            ("Sväng svagt till höger för att fortsätta på A9 mot Stuttgart", 18, 6),
            ("Håll till höger på A92 mot Hallbergmoos, München-Franz Josef Strauß", 12, 10),
            ("Ta avfarten", -1, 15),
            ("Håll till vänster", 21, 9),
            ("sväng vänster till Wartungsallee i rondellen", 10, 1),
            ("fortsätt till Fleming Way mot Marlborough, Cirencester i rondellen", -38, 0),
            ("Gör en U-sväng vid Olympiastraße", -173, 7),
            ("Sväng höger", 25, 2),
            ("Sväng vänster till Rue du Pré de la Salle", 6, 1),
            ("Fortsätt till Allée des Coquelicots", 19, 0),
        ]
        for (sentence, angle, turn) in real {
            XCTAssertEqual(ManeuverText.turn(in: sentence, angle: angle), turn, sentence)
        }
    }

    func testTheManeuverCountsNotTheStreet() {
        XCTAssertEqual(ManeuverText.turn(in: "Turn right onto Left Bank Road", angle: 80), 2)
        XCTAssertEqual(ManeuverText.turn(in: "Continue onto Right Street", angle: 5), 0)
        XCTAssertEqual(ManeuverText.turn(in: "Turn left onto The Magic Roundabout", angle: -66), 1)
        XCTAssertEqual(RoundaboutText.exit(in: "At the roundabout, take the third exit onto First Avenue"), 3)
        XCTAssertNil(RoundaboutText.exit(in: "At the roundabout, continue onto A 4"))
        XCTAssertEqual(ManeuverText.turn(in: "At the roundabout, continue onto Route 6", angle: -20), 0)
        XCTAssertNil(ManeuverText.turn(in: "", angle: 90))
    }

    func testSharpAndLeftHandTraffic() {
        XCTAssertEqual(ManeuverText.turn(in: "Rechts abbiegen", angle: 140), 4)
        XCTAssertEqual(ManeuverText.turn(in: "Take exit 4 toward Bath", angle: -10, leftHandTraffic: true), 14)
        XCTAssertEqual(ManeuverText.turn(in: "Take the exit on the left", angle: -10), 14)
        XCTAssertEqual(ManeuverText.turn(in: "Make a U-turn at High Street", angle: 178, leftHandTraffic: true), 8)
    }

    func testAShallowRightTurnIsNotStraightOn() {
        // 20 degrees only, but Apple says right
        let steps = [
            RouteStep(path: [Coordinate(latitude: 48, longitude: 11), Coordinate(latitude: 48.002, longitude: 11)],
                      instruction: "Rechts abbiegen auf Lenbachplatz"),
            RouteStep(path: [Coordinate(latitude: 48.002, longitude: 11), Coordinate(latitude: 48.004, longitude: 11.0011)],
                      instruction: "Ankunft am Ziel"),
        ]
        XCTAssertEqual(RouteGuide(steps: steps).maneuvers.first?.turn, 2)
    }

    func testOutAndBackDoesNotJumpToTheWayBack() {
        // up a road and back down it, points every ~110 m
        let up = (0...10).map { Coordinate(latitude: 48 + Double($0) * 0.001, longitude: 11) }
        let down = (0...10).map { Coordinate(latitude: 48.01 - Double($0) * 0.001, longitude: 11.00001) }
        var g = RouteGuide(steps: [RouteStep(path: up, instruction: "Bei X wenden"), RouteStep(path: down, instruction: "")])
        _ = g.progress(at: Coordinate(latitude: 48.0005, longitude: 11))
        // a metre nearer to the way back than to the way out
        let p = g.progress(at: Coordinate(latitude: 48.002, longitude: 11.00001))
        XCTAssertEqual(p.alongM, 222, accuracy: 5)
        XCTAssertEqual(p.next?.turn, 7)
    }

    func testAnnouncedEarlyThenRightBefore() {
        var a = Announcer()
        XCTAssertNil(a.call(at: 1000, distance: 600, speed: 14))
        XCTAssertEqual(a.call(at: 1000, distance: 245, speed: 14), .ahead(metres: 250))
        XCTAssertNil(a.call(at: 1000, distance: 200, speed: 14))
        XCTAssertEqual(a.call(at: 1000, distance: 50, speed: 14), .now)
        XCTAssertNil(a.call(at: 1000, distance: 30, speed: 14))
        // the next one is close already: only once
        XCTAssertEqual(a.call(at: 1050, distance: 50, speed: 14), .now)
        // a motorway: earlier
        XCTAssertEqual(a.call(at: 9000, distance: 530, speed: 36), .ahead(metres: 550))
    }

    func testWhatWasSaidAlongIsOnlySaidAtItsTurn() {
        var a = Announcer()
        XCTAssertEqual(a.call(at: 1000, distance: 245, speed: 14), .ahead(metres: 250))
        a.mention(at: 1140)
        XCTAssertEqual(a.call(at: 1000, distance: 50, speed: 14), .now)
        XCTAssertNil(a.call(at: 1140, distance: 130, speed: 14))
        XCTAssertEqual(a.call(at: 1140, distance: 50, speed: 14), .now)
        XCTAssertTrue(a.saidAhead)
    }

    /// The same roads as in `NavTextTest.java`.
    func testGermanRoadsGetTheirArticle() {
        for (road, said) in [("Mittenwalder Straße", " auf die Mittenwalder Straße"), ("Bahnhofstr.", " auf die Bahnhofstraße"),
                             ("Alter Weg", " auf den Alten Weg"), ("Münchner Ring", " auf den Münchner Ring"), ("Am Bahnhof", ", Am Bahnhof"),
                             ("B 11", " auf die B 11"), ("A95", " auf die A 95"), ("St 2062", " auf die Staatsstraße 2062"),
                             ("TÖL 7", " auf TÖL 7"), ("Tal", " auf Tal")] {
            XCTAssertEqual(Spoken.germanOnto(road), said)
        }
        XCTAssertEqual(Spoken.afterWords("Ausfahrt rechts nehmen", german: true), "die Ausfahrt rechts nehmen")
        XCTAssertEqual(Spoken.afterWords("Rechts abbiegen", german: true), "rechts abbiegen")
    }

    func testStayingOnTheRoadIsNoManeuver() {
        XCTAssertTrue(ManeuverText.isNothingToDo("Weiter auf B 11", turn: 0, angle: 5))
        XCTAssertTrue(ManeuverText.isNothingToDo("Turn right to stay on High Street", turn: 2, angle: 25))
        XCTAssertFalse(ManeuverText.isNothingToDo("Turn right to stay on High Street", turn: 2, angle: 80))
        XCTAssertFalse(ManeuverText.isNothingToDo("Turn right onto High Street", turn: 2, angle: 25))
    }

    func testPeaks() {
        var p = LivePeaks()
        p.add(speedKmh: 80, rpm: 6000, leanDeg: -20)
        p.add(speedKmh: 60, rpm: 9100, leanDeg: 31)
        p.add(speedKmh: nil, rpm: nil, leanDeg: .nan)
        XCTAssertEqual(p.speedKmh, 80)
        XCTAssertEqual(p.rpm, 9100)
        XCTAssertEqual(p.leanLeftDeg, 20)
        XCTAssertEqual(p.leanRightDeg, 31)
    }

    /// The arrow goes to the side the dash's turn id names.
    func testArrowSides() {
        for (id, name) in KawaProtocol.turnNames.enumerated().prefix(18) where name.lowercased().hasSuffix("left") || name.lowercased().hasSuffix("right") {
            XCTAssertEqual(KawaProtocol.turnGoesLeft(id), name.lowercased().hasSuffix("left"), name)
        }
    }
}
