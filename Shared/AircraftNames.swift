// Friendly aircraft model names from ICAO type designators ("A21N" → "Airbus A321neo"), so every
// surface shows the same readable name instead of raw registry strings like "Airbus A321 231SL".
// Compact on purpose: the designators seen most over North America and Europe. Anything else falls
// back to the registry model, then the designator.

import Foundation

enum AircraftNames {
    /// The friendly name for an ICAO type designator, or nil when it isn't in the table.
    static func friendly(_ typeCode: String) -> String? {
        let code = typeCode.trimmingCharacters(in: .whitespaces).uppercased()
        return code.isEmpty ? nil : table[code]
    }

    static let table: [String: String] = [
        // Airbus
        "A19N": "Airbus A319neo", "A20N": "Airbus A320neo", "A21N": "Airbus A321neo",
        "A318": "Airbus A318", "A319": "Airbus A319", "A320": "Airbus A320", "A321": "Airbus A321",
        "A306": "Airbus A300", "A30B": "Airbus A300", "A310": "Airbus A310",
        "A332": "Airbus A330-200", "A333": "Airbus A330-300", "A337": "Airbus BelugaXL", "A338": "Airbus A330-800neo",
        "A339": "Airbus A330-900neo", "A342": "Airbus A340-200", "A343": "Airbus A340-300", "A345": "Airbus A340-500",
        "A346": "Airbus A340-600", "A359": "Airbus A350-900", "A35K": "Airbus A350-1000", "A388": "Airbus A380",
        "BCS1": "Airbus A220-100", "BCS3": "Airbus A220-300", "A400": "Airbus A400M",
        // Boeing
        "B712": "Boeing 717", "B721": "Boeing 727-100", "B722": "Boeing 727-200",
        "B732": "Boeing 737-200", "B733": "Boeing 737-300", "B734": "Boeing 737-400", "B735": "Boeing 737-500",
        "B736": "Boeing 737-600", "B737": "Boeing 737-700", "B738": "Boeing 737-800", "B739": "Boeing 737-900",
        "B37M": "Boeing 737 MAX 7", "B38M": "Boeing 737 MAX 8", "B39M": "Boeing 737 MAX 9", "B3XM": "Boeing 737 MAX 10",
        "B741": "Boeing 747-100", "B742": "Boeing 747-200", "B743": "Boeing 747-300", "B744": "Boeing 747-400",
        "B748": "Boeing 747-8", "B74S": "Boeing 747SP",
        "B752": "Boeing 757-200", "B753": "Boeing 757-300",
        "B762": "Boeing 767-200", "B763": "Boeing 767-300", "B764": "Boeing 767-400",
        "B772": "Boeing 777-200", "B77L": "Boeing 777-200LR", "B773": "Boeing 777-300", "B77W": "Boeing 777-300ER",
        "B778": "Boeing 777-8", "B779": "Boeing 777-9",
        "B788": "Boeing 787-8", "B789": "Boeing 787-9", "B78X": "Boeing 787-10",
        "C17": "Boeing C-17 Globemaster", "K35R": "Boeing KC-135", "P8": "Boeing P-8 Poseidon", "E3TF": "Boeing E-3 Sentry",
        // McDonnell Douglas
        "MD11": "McDonnell Douglas MD-11", "MD82": "McDonnell Douglas MD-82", "MD83": "McDonnell Douglas MD-83",
        "MD88": "McDonnell Douglas MD-88", "MD90": "McDonnell Douglas MD-90", "DC10": "McDonnell Douglas DC-10",
        // Embraer
        "E170": "Embraer E170", "E75L": "Embraer E175", "E75S": "Embraer E175", "E190": "Embraer E190",
        "E195": "Embraer E195", "E290": "Embraer E190-E2", "E295": "Embraer E195-E2",
        "E135": "Embraer ERJ 135", "E145": "Embraer ERJ 145", "E45X": "Embraer ERJ 145XR",
        "E35L": "Embraer Legacy 600", "E50P": "Embraer Phenom 100", "E55P": "Embraer Phenom 300",
        "E545": "Embraer Legacy 450", "E550": "Embraer Praetor 600",
        // Bombardier / Canadair / De Havilland Canada
        "CRJ1": "Bombardier CRJ100", "CRJ2": "Bombardier CRJ200", "CRJ7": "Bombardier CRJ700",
        "CRJ9": "Bombardier CRJ900", "CRJX": "Bombardier CRJ1000",
        "DH8A": "Dash 8-100", "DH8B": "Dash 8-200", "DH8C": "Dash 8-300", "DH8D": "Dash 8-400",
        "DHC6": "DHC-6 Twin Otter", "DHC2": "DHC-2 Beaver",
        "CL30": "Bombardier Challenger 300", "CL35": "Bombardier Challenger 350", "CL60": "Bombardier Challenger 600",
        "GL5T": "Bombardier Global 5000", "GLEX": "Bombardier Global Express", "GL7T": "Bombardier Global 7500",
        "LJ35": "Learjet 35", "LJ45": "Learjet 45", "LJ60": "Learjet 60", "LJ75": "Learjet 75",
        // ATR and other regional
        "AT43": "ATR 42-300", "AT45": "ATR 42-500", "AT46": "ATR 42-600",
        "AT72": "ATR 72", "AT75": "ATR 72-500", "AT76": "ATR 72-600",
        "SF34": "Saab 340", "SB20": "Saab 2000", "JS41": "BAe Jetstream 41", "B190": "Beechcraft 1900",
        // Business jets
        "C25A": "Cessna Citation CJ2", "C25B": "Cessna Citation CJ3", "C25C": "Cessna Citation CJ4",
        "C510": "Cessna Citation Mustang", "C525": "Cessna CitationJet", "C550": "Cessna Citation II",
        "C560": "Cessna Citation V", "C56X": "Cessna Citation Excel", "C680": "Cessna Citation Sovereign",
        "C68A": "Cessna Citation Latitude", "C700": "Cessna Citation Longitude", "C750": "Cessna Citation X",
        "GLF4": "Gulfstream IV", "GLF5": "Gulfstream V", "GLF6": "Gulfstream G650", "G280": "Gulfstream G280",
        "GA5C": "Gulfstream G500", "GA6C": "Gulfstream G600", "GA7C": "Gulfstream G700",
        "F2TH": "Dassault Falcon 2000", "F900": "Dassault Falcon 900", "FA7X": "Dassault Falcon 7X",
        "FA8X": "Dassault Falcon 8X", "FA50": "Dassault Falcon 50",
        "H25B": "Hawker 800", "HDJT": "HondaJet", "PC24": "Pilatus PC-24", "SF50": "Cirrus Vision Jet",
        // Turboprops and piston GA
        "PC12": "Pilatus PC-12", "TBM7": "Daher TBM 700", "TBM8": "Daher TBM 850", "TBM9": "Daher TBM 900",
        "BE20": "Beechcraft King Air 200", "BE30": "Beechcraft King Air 350", "BE9L": "Beechcraft King Air 90",
        "BE35": "Beechcraft Bonanza", "BE36": "Beechcraft Bonanza", "BE58": "Beechcraft Baron",
        "C208": "Cessna Caravan", "C150": "Cessna 150", "C152": "Cessna 152", "C162": "Cessna Skycatcher",
        "C170": "Cessna 170", "C172": "Cessna 172 Skyhawk", "C177": "Cessna Cardinal", "C182": "Cessna 182 Skylane",
        "C206": "Cessna 206 Stationair", "C210": "Cessna 210 Centurion", "C310": "Cessna 310", "C340": "Cessna 340",
        "P28A": "Piper Cherokee", "P28B": "Piper Cherokee", "P28R": "Piper Arrow", "PA32": "Piper Saratoga",
        "PA34": "Piper Seneca", "PA44": "Piper Seminole", "PA46": "Piper Malibu", "P46T": "Piper Meridian",
        "SR20": "Cirrus SR20", "SR22": "Cirrus SR22", "S22T": "Cirrus SR22T",
        "DA40": "Diamond DA40", "DA42": "Diamond DA42", "DA62": "Diamond DA62", "M20P": "Mooney M20",
        "M20T": "Mooney M20", "RV7": "Van's RV-7", "RV8": "Van's RV-8", "RV10": "Van's RV-10",
        // Helicopters
        "R22": "Robinson R22", "R44": "Robinson R44", "R66": "Robinson R66",
        "EC20": "Airbus H120", "EC30": "Airbus H130", "EC35": "Airbus H135", "EC45": "Airbus H145",
        "AS50": "Airbus H125", "AS55": "Airbus AS355", "AS65": "Airbus H155 Dauphin",
        "B06": "Bell 206", "B407": "Bell 407", "B412": "Bell 412", "B429": "Bell 429", "B505": "Bell 505",
        "S76": "Sikorsky S-76", "S92": "Sikorsky S-92", "H60": "Sikorsky Black Hawk",
        "A109": "Leonardo AW109", "A139": "Leonardo AW139", "A169": "Leonardo AW169",
        // Military transports
        "C130": "Lockheed C-130 Hercules", "C30J": "Lockheed C-130J Hercules", "C5M": "Lockheed C-5 Galaxy",
        "V22": "Bell Boeing V-22 Osprey",
    ]
}

extension Flight {
    /// The aircraft as every surface names it: the friendly name for the type designator
    /// ("Airbus A321neo"), else the registry model, else the designator. Empty when nothing is known.
    var modelName: String {
        if let name = AircraftNames.friendly(typeCode) { return name }
        if let m = aircraft?.model?.trimmingCharacters(in: .whitespaces), !m.isEmpty { return m }
        return typeCode
    }

    /// The exact variant from the registry ("Airbus A321 231SL"), as secondary text, when it says
    /// more than `modelName`. Nil otherwise.
    var modelVariant: String? {
        guard let m = aircraft?.model?.trimmingCharacters(in: .whitespaces), !m.isEmpty,
              m.caseInsensitiveCompare(modelName) != .orderedSame else { return nil }
        return m
    }
}
