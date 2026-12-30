import Foundation

enum CockpitScenario: String, CaseIterable {
    case standard = "SC-01", repeatRun = "SC-02", signal = "SC-03"
    case leading = "LC-01", medical = "MC-01", timing = "TIME-01"
    case offline = "CONN-01", publication = "RATS-01", isolation = "DATA-01"

    enum Step {
        case begin(Crew), drive(Int, Int), lap, finish
        case gps(SyntheticGPS.Source), link(Bool, Bool), edit(TestSeries.Change), wait(Int)
    }

    var title: String {
        switch self {
        case .standard: "Нейтрализация"
        case .repeatRun: "Повторный выезд"
        case .signal: "Потеря GPS"
        case .leading: "Прогревочный круг"
        case .medical: "Выезд MC"
        case .timing: "Перенос старта"
        case .offline: "Разрыв связи"
        case .publication: "Обновление RATS"
        case .isolation: "Изоляция данных"
        }
    }

    var steps: [Step] {
        switch self {
        case .standard: [.begin(.SC), .drive(90, 30), .lap, .drive(80, 35), .lap, .finish]
        case .repeatRun: [.begin(.SC), .drive(60, 25), .lap, .finish, .wait(10), .begin(.SC), .drive(72, 30), .lap, .finish]
        case .signal: [.begin(.SC), .drive(72, 10), .gps(.frozen), .wait(8), .gps(.lost), .wait(10), .gps(.live), .drive(72, 10), .finish]
        case .leading: [.begin(.LC), .drive(90, 60), .lap, .finish]
        case .medical: [.begin(.MC), .drive(72, 20), .drive(0, 20), .drive(54, 25), .finish]
        case .timing: [.wait(540), .edit(.move), .wait(240), .wait(120)]
        case .offline: [.begin(.SC), .drive(54, 10), .link(false, false), .edit(.add), .drive(72, 20), .lap, .link(true, false), .finish]
        case .publication: [.link(true, true), .edit(.move), .edit(.cancel), .edit(.add), .wait(60), .link(true, false)]
        case .isolation: [.begin(.SC), .drive(90, 10), .lap, .finish, .begin(.LC), .drive(72, 10), .lap, .finish,
                          .begin(.MC), .drive(36, 10), .finish]
        }
    }
}

extension CockpitLab {
    @discardableResult
    func perform(_ step: CockpitScenario.Step) -> String {
        switch step {
        case .begin(let role):
            select(role)
            if session == nil, let race = schedule.first(where: { $0.isRace && $0.status == "scheduled" }) {
                seek(race.plannedStart)
            }
            start()
            return active == nil ? "Нет текущей сессии" : "Начало · \(role.rawValue)"
        case .drive(let value, let seconds):
            speed(Double(value))
            advance(Double(seconds))
            return (value == 0 ? "Стоянка" : "Движение") + " · \(seconds) с"
        case .lap: lap(1); return "Круг +1"
        case .finish: finish(); speed(0); return "Возвращение"
        case .gps(let source): signal(source); return source.rawValue
        case .link(let online, let hold):
            link(online, hold: hold)
            return hold ? "Задержка" : online ? "Связь восстановлена" : "Без связи"
        case .edit(let change): request(change); return change.rawValue
        case .wait(let seconds): advance(Double(seconds)); return "+\(seconds) с"
        }
    }
}
