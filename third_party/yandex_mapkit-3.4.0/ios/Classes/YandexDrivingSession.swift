import Foundation
import YandexMapsMobile

public class YandexDrivingSession: NSObject {
  private var id: Int
  private var session: YMKDrivingSession
  private let methodChannel: FlutterMethodChannel!
  private var onClose: (Int) -> ()

  public required init(
    id: Int,
    session: YMKDrivingSession,
    registrar: FlutterPluginRegistrar,
    onClose: @escaping ((Int) -> ())
  ) {
    self.id = id
    self.session = session
    self.onClose = onClose

    methodChannel = FlutterMethodChannel(
      name: "yandex_mapkit/yandex_driving_session_\(id)",
      binaryMessenger: registrar.messenger()
    )

    super.init()

    weak var weakSelf = self
    self.methodChannel.setMethodCallHandler({ weakSelf?.handle($0, result: $1) })
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "cancel":
      cancel()
      result(nil)
    case "retry":
      retry(result)
    case "close":
      close()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  public func cancel() {
    session.cancel()
  }

  public func retry(_ result: @escaping FlutterResult) {
    session.retry(routeHandler: {(drivingResponse: [YMKDrivingRoute]?, error: Error?) -> Void in
      self.handleResponse(drivingResponse: drivingResponse, error: error, result: result)
    })
  }

  public func close() {
    session.cancel()

    onClose(id)
  }

  public func handleResponse(drivingResponse: [YMKDrivingRoute]?, error: Error?, result: @escaping FlutterResult) {
    if let response = drivingResponse {
      onSuccess(response, result)
    } else {
      onError(error!, result)
    }
  }

  private func onSuccess(_ res: [YMKDrivingRoute], _ result: @escaping FlutterResult) {
    let routes = res.map { (route) -> [String: Any] in
      let weight = route.metadata.weight

      var response: [String: Any] = [
        "polyline": Utils.polylineToJson(route.geometry),
        "hasTolls": route.metadata.flags.hasTolls,
        "hasFerries": route.metadata.flags.hasFerries,
        "hasUnpavedRoads": route.metadata.flags.hasUnpavedRoads,
        "jamTypes": route.jamSegments.map { jamTypeName($0.jamType) },
        "maneuverPositions": maneuverPositions(route),
        "metadata": [
          "weight": [
            "time": Utils.localizedValueToJson(weight.time),
            "timeWithTraffic": Utils.localizedValueToJson(weight.timeWithTraffic),
            "distance": Utils.localizedValueToJson(weight.distance)
          ]
        ]
      ]
      if let uTurn = firstUTurn(route) {
        response["firstUTurnIndex"] = Int(uTurn.position.segmentIndex)
        response["firstUTurnSegmentOffset"] = uTurn.position.segmentPosition
        response["firstUTurnRight"] = uTurn.right
      }
      return response
    }

    let arguments: [String: Any] = [
      "routes": routes
    ]

    result(arguments)
  }

  private func jamTypeName(_ type: YMKJamType) -> String {
    switch type {
    case .free: return "FREE"
    case .light: return "LIGHT"
    case .hard: return "HARD"
    case .veryHard: return "VERY_HARD"
    case .blocked: return "BLOCKED"
    default: return "UNKNOWN"
    }
  }

  private func maneuverPositions(_ route: YMKDrivingRoute) -> [Double] {
    let turns: [YMKDrivingAction] = [
      .slightLeft, .slightRight, .left, .right, .hardLeft, .hardRight,
      .forkLeft, .forkRight, .uturnLeft, .uturnRight, .enterRoundabout,
      .leaveRoundabout, .exitLeft, .exitRight
    ]
    let turnActions = Set(turns.map { $0.rawValue })
    return route.sections.compactMap { section in
      guard let action = section.metadata.annotation.action?.uintValue,
            turnActions.contains(action) else { return nil }
      let begin = section.geometry.begin
      return Double(begin.segmentIndex) + Double(begin.segmentPosition)
    }
  }

  private func firstUTurn(_ route: YMKDrivingRoute) -> (position: YMKPolylinePosition, right: Bool)? {
    for section in route.sections {
      let begin = section.geometry.begin
      guard let action = section.metadata.annotation.action?.uintValue else { continue }
      if action == YMKDrivingAction.uturnLeft.rawValue || action == YMKDrivingAction.uturnRight.rawValue {
        return (begin, action == YMKDrivingAction.uturnRight.rawValue)
      }
      if begin.segmentIndex == 0 && begin.segmentPosition == 0 { continue }
      if action == YMKDrivingAction.straight.rawValue || action == YMKDrivingAction.unknown.rawValue {
        continue
      }
      break
    }
    return nil
  }

  private func onError(_ error: Error, _ result: @escaping FlutterResult) {
    result(Utils.errorToJson(error))
  }
}
