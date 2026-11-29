// Hubs and focus cities of major operators. A flight descending into its own operator's hub is
// far more often the next leg of a multi-leg flight number, or a stale schedule, than a
// diversion, so the diversion check doesn't claim one there (see `FlightSituation.assess`).
// Pure data; airport codes are IATA, as in `airports.csv`.

import Foundation

enum OperatorHubs {
    /// Hubs and focus cities by ICAO airline designator (the callsign prefix). Regional operators
    /// list the hubs of the mainline carriers they fly for.
    static let byICAO: [String: Set<String>] = [
        // United States: mainline
        "UAL": ["ORD", "DEN", "IAH", "EWR", "SFO", "IAD", "LAX", "GUM"],
        "AAL": ["DFW", "CLT", "ORD", "MIA", "PHL", "PHX", "DCA", "LAX", "JFK", "LGA"],
        "DAL": ["ATL", "DTW", "MSP", "SLC", "JFK", "LGA", "BOS", "LAX", "SEA", "CVG"],
        "SWA": ["MDW", "DAL", "HOU", "BWI", "LAS", "DEN", "PHX", "OAK", "ATL", "BNA", "MCO", "STL",
                "AUS", "SAN", "LAX", "SJC", "SMF", "MCI", "MSY", "TPA", "FLL", "SAT", "MKE", "HNL"],
        "ASA": ["SEA", "PDX", "ANC", "SFO", "LAX", "SAN"],
        "JBU": ["JFK", "BOS", "FLL", "MCO", "SJU", "LAX", "EWR"],
        "NKS": ["FLL", "LAS", "MCO", "DTW", "ACY", "ATL"],
        "FFT": ["DEN", "LAS", "MCO", "PHL", "ATL", "ORD", "MIA", "TPA", "CVG"],
        "AAY": ["LAS", "PIE", "SFB", "AZA", "PGD", "BLI", "IWA"],
        "HAL": ["HNL", "OGG", "KOA", "LIH"],
        "SCX": ["MSP"],
        "MXY": ["CHS", "TPA", "MCO", "PVD", "HPN", "RIC"],
        // United States: regionals (the hubs of the brands they fly for)
        "SKW": ["ORD", "DEN", "IAH", "SFO", "LAX", "SLC", "DTW", "MSP", "SEA", "DFW", "PHX", "PDX"],
        "RPA": ["EWR", "ORD", "IAD", "IAH", "DCA", "PHL", "LGA", "CLT", "JFK", "BOS", "ATL", "DTW", "IND"],
        "ENY": ["DFW", "ORD", "MIA", "LGA", "CLT"],
        "PDT": ["CLT", "PHL", "DCA"],
        "JIA": ["CLT", "DCA", "PHL"],
        "EDV": ["ATL", "DTW", "MSP", "JFK", "LGA", "CVG"],
        "ASH": ["IAH", "DEN", "IAD"],
        "GJS": ["ORD", "IAD", "DEN", "IAH"],
        "CPZ": ["LAX", "SEA", "MSP"],
        "QXE": ["SEA", "PDX", "BOI", "GEG"],
        "UCA": ["IAH", "DEN", "IAD"],
        "AWI": ["ORD", "PHL", "DCA", "CLT"],
        // United States: cargo
        "FDX": ["MEM", "IND", "OAK", "EWR", "AFW", "ANC"],
        "UPS": ["SDF", "ONT", "PHL", "RFD", "DFW", "ANC"],
        "ABX": ["CVG", "ILN"],
        "ATN": ["CVG", "ILN"],
        "GTI": ["CVG", "ANC", "MIA", "ORD"],
        "PAC": ["CVG", "ANC"],
        // Canada and Mexico
        "ACA": ["YYZ", "YUL", "YVR", "YYC"],
        "JZA": ["YYZ", "YUL", "YVR", "YYC", "YHZ", "YOW"],
        "WJA": ["YYC", "YVR", "YYZ", "YEG", "YWG"],
        "POE": ["YTZ", "YYZ", "YOW", "YUL"],
        "TSC": ["YUL", "YYZ"],
        "AMX": ["MEX", "MTY", "GDL"],
        "VOI": ["GDL", "TIJ", "MEX", "CUN"],
        "VIV": ["MTY", "MEX", "CUN", "GDL"],
        // Europe
        "BAW": ["LHR", "LGW", "LCY"],
        "VIR": ["LHR", "MAN"],
        "DLH": ["FRA", "MUC"],
        "AFR": ["CDG", "ORY"],
        "KLM": ["AMS"],
        "IBE": ["MAD"],
        "EIN": ["DUB", "SNN", "ORK"],
        "SWR": ["ZRH", "GVA"],
        "AUA": ["VIE"],
        "SAS": ["CPH", "ARN", "OSL"],
        "FIN": ["HEL"],
        "TAP": ["LIS", "OPO"],
        "ITY": ["FCO", "LIN"],
        "LOT": ["WAW"],
        "THY": ["IST"],
        "PGT": ["SAW"],
        "ICE": ["KEF"],
        "CFG": ["FRA"],
        "EWG": ["DUS", "CGN", "HAM", "STR"],
        "VLG": ["BCN"],
        "RYR": ["STN", "DUB", "BGY", "CRL", "MAN", "LTN", "BCN", "MAD"],
        "EZY": ["LGW", "LTN", "STN", "MAN", "BRS", "EDI", "GVA", "BSL", "AMS", "CDG", "ORY", "BER", "MXP"],
        "WZZ": ["BUD", "OTP", "WAW", "KTW", "LTN"],
        "NOZ": ["OSL", "ARN", "CPH", "HEL", "BGO"],
        // Middle East and Africa
        "UAE": ["DXB"],
        "QTR": ["DOH"],
        "ETD": ["AUH"],
        "SVA": ["JED", "RUH"],
        "ELY": ["TLV"],
        "FDB": ["DXB"],
        "RJA": ["AMM"],
        "GFA": ["BAH"],
        "OMA": ["MCT"],
        "ETH": ["ADD"],
        "KQA": ["NBO"],
        "SAA": ["JNB"],
        "RAM": ["CMN"],
        "MSR": ["CAI"],
        // Asia and Pacific
        "SIA": ["SIN"],
        "CPA": ["HKG"],
        "JAL": ["HND", "NRT"],
        "ANA": ["HND", "NRT"],
        "KAL": ["ICN"],
        "AAR": ["ICN"],
        "CCA": ["PEK", "CTU"],
        "CES": ["PVG", "SHA", "KMG"],
        "CSN": ["CAN", "PKX"],
        "EVA": ["TPE"],
        "CAL": ["TPE"],
        "THA": ["BKK"],
        "MAS": ["KUL"],
        "AXM": ["KUL"],
        "GIA": ["CGK"],
        "PAL": ["MNL"],
        "HVN": ["HAN", "SGN"],
        "QFA": ["SYD", "MEL", "BNE", "PER"],
        "ANZ": ["AKL", "CHC", "WLG"],
        "VOZ": ["BNE", "SYD", "MEL"],
        "AIC": ["DEL", "BOM", "BLR"],
        "IGO": ["DEL", "BOM", "BLR", "HYD", "CCU", "MAA"],
        // Latin America
        "LAN": ["SCL", "LIM", "GRU", "BOG"],
        "TAM": ["GRU", "BSB"],
        "AVA": ["BOG", "SAL", "LIM"],
        "CMP": ["PTY"],
        "GLO": ["GRU", "CGH", "GIG", "BSB"],
        "AZU": ["VCP", "CNF", "REC"],
        "ARG": ["EZE", "AEP"],
    ]

    /// ICAO designators of the carriers above by IATA designator (as adsbdb reports it in `RouteInfo.airlineCode`).
    static let icaoByIATA: [String: String] = [
        "UA": "UAL", "AA": "AAL", "DL": "DAL", "WN": "SWA", "AS": "ASA", "B6": "JBU", "NK": "NKS",
        "F9": "FFT", "G4": "AAY", "HA": "HAL", "SY": "SCX", "MX": "MXY", "OO": "SKW", "YX": "RPA",
        "MQ": "ENY", "PT": "PDT", "OH": "JIA", "9E": "EDV", "YV": "ASH", "G7": "GJS", "CP": "CPZ",
        "QX": "QXE", "C5": "UCA", "ZW": "AWI", "FX": "FDX", "5X": "UPS",
        "AC": "ACA", "QK": "JZA", "WS": "WJA", "PD": "POE", "TS": "TSC", "AM": "AMX", "Y4": "VOI", "VB": "VIV",
        "BA": "BAW", "VS": "VIR", "LH": "DLH", "AF": "AFR", "KL": "KLM", "IB": "IBE", "EI": "EIN",
        "LX": "SWR", "OS": "AUA", "SK": "SAS", "AY": "FIN", "TP": "TAP", "AZ": "ITY", "LO": "LOT",
        "TK": "THY", "PC": "PGT", "FI": "ICE", "DE": "CFG", "EW": "EWG", "VY": "VLG", "FR": "RYR",
        "U2": "EZY", "W6": "WZZ", "DY": "NOZ",
        "EK": "UAE", "QR": "QTR", "EY": "ETD", "SV": "SVA", "LY": "ELY", "FZ": "FDB", "RJ": "RJA",
        "GF": "GFA", "WY": "OMA", "ET": "ETH", "KQ": "KQA", "SA": "SAA", "AT": "RAM", "MS": "MSR",
        "SQ": "SIA", "CX": "CPA", "JL": "JAL", "NH": "ANA", "KE": "KAL", "OZ": "AAR", "CA": "CCA",
        "MU": "CES", "CZ": "CSN", "BR": "EVA", "CI": "CAL", "TG": "THA", "MH": "MAS", "AK": "AXM",
        "GA": "GIA", "PR": "PAL", "VN": "HVN", "QF": "QFA", "NZ": "ANZ", "VA": "VOZ", "AI": "AIC",
        "6E": "IGO", "LA": "LAN", "JJ": "TAM", "AV": "AVA", "CM": "CMP", "G3": "GLO", "AD": "AZU", "AR": "ARG",
    ]

    /// Hubs of the operator flying `f` (its callsign prefix) and of the brand it's sold under
    /// (the route's IATA designator, e.g. a SkyWest flight sold as United). Empty when unknown.
    static func hubs(for f: Flight) -> Set<String> {
        var out = Set<String>()
        if let icao = f.airlineICAO, let h = byICAO[icao] { out.formUnion(h) }
        if let iata = f.airlineCode?.uppercased(), let icao = icaoByIATA[iata], let h = byICAO[icao] { out.formUnion(h) }
        return out
    }

    /// Whether `airport` is a hub or focus city of the operator flying `f`.
    static func isHub(_ airport: Airport, for f: Flight) -> Bool {
        hubs(for: f).contains(airport.code.uppercased())
    }
}
