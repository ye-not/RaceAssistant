import MapKit
import Network
import SwiftData
import SwiftUI

struct CircuitPoint: Decodable {
    let name, city, country, source, checkedAt: String
    let legacyCity: String?
    let latitude, longitude: Double

    static let catalog: [String: CircuitPoint] = {
        struct Catalog: Decodable { let mapPoints: [CircuitPoint] }
        guard let url = Bundle.main.url(forResource: "CircuitCatalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode(Catalog.self, from: data) else { return [:] }
        return Dictionary(entries.mapPoints.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }()

    static func coordinate(_ track: Circuit) -> CLLocationCoordinate2D? {
        // A partial edit must never combine user and catalog coordinates.
        if track.latitude != nil || track.longitude != nil {
            guard track.hasCoordinates, let lat = track.latitude, let lon = track.longitude else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        guard let point = catalog[track.name], point.city == track.city || point.legacyCity == track.city, point.country == track.country else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
        return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }
}

private final class CircuitPin: MKPointAnnotation {
    let id: PersistentIdentifier
    var followed: Bool
    var upcoming: Bool

    init?(_ item: ExplorerItem) {
        guard case .track(let track) = item.object, let position = CircuitPoint.coordinate(track) else { return nil }
        id = item.id
        followed = item.followed
        upcoming = item.next != nil
        super.init()
        coordinate = position
        title = item.name
    }
}

private struct CircuitMapView: UIViewRepresentable {
    let pins: [CircuitPin]
    @Binding var selection: PersistentIdentifier?
    @Binding var failed: Bool
    @Binding var width: Int
    let fit: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "track")
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "group")
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.parent
        coordinator.parent = self
        let ids = Set(pins.map(\.id))
        let removed = coordinator.installed.filter { !ids.contains($0.key) }
        map.removeAnnotations(Array(removed.values))
        for id in removed.keys { coordinator.installed[id] = nil }
        var added = [CircuitPin]()
        for pin in pins {
            if let old = coordinator.installed[pin.id] {
                if old.coordinate.latitude != pin.coordinate.latitude || old.coordinate.longitude != pin.coordinate.longitude {
                    old.coordinate = pin.coordinate
                }
                old.title = pin.title
                old.followed = pin.followed
                old.upcoming = pin.upcoming
                if let marker = map.view(for: old) as? MKMarkerAnnotationView {
                    coordinator.style(marker, pin: old)
                }
            } else {
                coordinator.installed[pin.id] = pin
                added.append(pin)
            }
        }
        map.addAnnotations(added)
        if !added.isEmpty || !removed.isEmpty || previous.fit != fit {
            coordinator.show(Array(coordinator.installed.values), on: map, animated: previous.fit != fit)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: CircuitMapView
        var installed: [PersistentIdentifier: CircuitPin] = [:]
        init(_ parent: CircuitMapView) { self.parent = parent }

        func show(_ points: [CircuitPin], on map: MKMapView, animated: Bool) {
            guard let first = points.first else { return }
            let rect = points.reduce(MKMapRect.null) { area, pin in
                let p = MKMapPoint(pin.coordinate)
                return area.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
            }
            if rect.width < 100 && rect.height < 100 {
                map.setRegion(MKCoordinateRegion(center: first.coordinate, latitudinalMeters: 9000,
                                                 longitudinalMeters: 9000), animated: animated)
            } else {
                map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 68, left: 36, bottom: 42, right: 36),
                                      animated: animated)
            }
        }

        func style(_ marker: MKMarkerAnnotationView, pin: CircuitPin) {
            marker.markerTintColor = parent.selection == pin.id ? .systemIndigo : (pin.upcoming ? .systemTeal : .systemGray)
            marker.glyphImage = UIImage(systemName: pin.followed ? "star.fill" : (pin.upcoming ? "flag.checkered" : "road.lanes"))
            marker.glyphTintColor = pin.followed ? .systemYellow : .white
            marker.displayPriority = parent.selection == pin.id ? .required : .defaultHigh
            marker.accessibilityLabel = [pin.title, pin.followed ? "Подписка" : nil,
                                         pin.upcoming ? "Есть мероприятия" : nil].compactMap { $0 }.joined(separator: ", ")
            marker.accessibilityIdentifier = "map.track." + (pin.title ?? "")
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let cluster = annotation as? MKClusterAnnotation {
                let view = map.dequeueReusableAnnotationView(withIdentifier: "group", for: cluster) as! MKMarkerAnnotationView
                view.markerTintColor = .systemBlue
                view.glyphText = String(cluster.memberAnnotations.count)
                view.titleVisibility = .hidden
                view.accessibilityLabel = "Автодромов: " + String(cluster.memberAnnotations.count)
                view.accessibilityIdentifier = "map.cluster"
                return view
            }
            guard let pin = annotation as? CircuitPin else { return nil }
            let view = map.dequeueReusableAnnotationView(withIdentifier: "track", for: pin) as! MKMarkerAnnotationView
            view.clusteringIdentifier = "circuits"
            style(view, pin: pin)
            return view
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            if let cluster = view.annotation as? MKClusterAnnotation {
                map.deselectAnnotation(cluster, animated: false)
                parent.selection = nil
                show(cluster.memberAnnotations.compactMap { $0 as? CircuitPin }, on: map, animated: true)
            } else if let pin = view.annotation as? CircuitPin {
                parent.selection = pin.id
                map.deselectAnnotation(pin, animated: false)
            }
        }

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) {
            let width = Int(map.visibleMapRect.width * MKMetersPerMapPointAtLatitude(map.centerCoordinate.latitude) / 1000)
            DispatchQueue.main.async { self.parent.width = width }
        }

        func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { parent.failed = true }
        }
        func mapViewDidFinishLoadingMap(_ mapView: MKMapView) { parent.failed = false }
    }
}

struct CircuitMap: View {
    let items: [ExplorerItem]
    @Binding var selection: PersistentIdentifier?
    let list: () -> Void
    let open: (ExplorerItem.Object) -> Void
    @State private var offline = false
    @State private var failed = false
    @State private var fit = 0
    @State private var width = 0

    var body: some View {
        let pins = items.compactMap { CircuitPin($0) }
        VStack(spacing: 0) {
            if offline || failed {
                Button(action: list) {
                    Label("Подложка может быть недоступна · К списку", systemImage: "wifi.slash")
                }.font(.footnote).padding(8)
            }
            CircuitMapView(pins: pins, selection: $selection, failed: $failed, width: $width, fit: fit)
                .overlay(alignment: .topTrailing) {
                    Button { fit += 1 } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                    }.accessibilityLabel("Показать все трассы")
                        .accessibilityValue("\(width) км")
                        .accessibilityIdentifier("map.fit").padding(8)
                }
                .overlay {
                    if pins.isEmpty {
                        ContentUnavailableView {
                            Label(items.isEmpty ? "Ничего не найдено" : "Нет координат", systemImage: "map")
                        } description: {
                            Text(items.isEmpty ? "Измените запрос или фильтры." : "Эти трассы доступны в списке.")
                        } actions: { Button("К списку", action: list) }
                        .background(.regularMaterial)
                    }
                }
            if let item = items.first(where: { $0.id == selection }), case .track(let track) = item.object {
                VStack(alignment: .leading, spacing: 6) {
                    ExplorerRow(item: item, compact: true) { open(item.object) }
                    let config = track.defaultConfiguration
                    let length = config?.lengthMeters ?? track.lengthMeters
                    let info = [config?.name, length.map { String(format: "%.3f км", $0 / 1000) }].compactMap { $0 }
                    if !info.isEmpty { Text(info.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                    if let event = item.next {
                        NavigationLink { StageDetailView(stage: event) } label: {
                            Label((event.isTesting ? "Тесты" : "Гонка") + " · " + event.name + " · " + Grandstand.dates(event),
                                  systemImage: event.isTesting ? "stopwatch" : "flag.checkered")
                                .font(.subheadline.weight(.medium)).lineLimit(2)
                        }.accessibilityIdentifier("map.event")
                    }
                }.padding(.horizontal).padding(.vertical, 10)
            } else if !pins.isEmpty {
                HStack {
                    Label("Подписка", systemImage: "star.fill").foregroundStyle(.orange)
                    Label("Впереди", systemImage: "flag.checkered").foregroundStyle(.teal)
                    Spacer()
                    Button("На карте \(pins.count) из \(items.count)", action: list)
                }.font(.caption).padding(12)
            }
        }
        .onChange(of: pins.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["RA_UI_NO_PATH"] == "1" { offline = true; return }
            #endif
            let monitor = NWPathMonitor()
            let statuses = AsyncStream<Bool> { stream in
                monitor.pathUpdateHandler = { path in stream.yield(path.status == .unsatisfied) }
                stream.onTermination = { _ in monitor.cancel() }
                monitor.start(queue: DispatchQueue(label: "CircuitMap.connectivity"))
            }
            for await status in statuses { offline = status }
        }
    }
}
