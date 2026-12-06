import YandexMapsMobile

private final class PlacemarkModelAsset: NSObject, YRTDataProviderWithId {
  private let key: String
  private let url: URL

  init(key: String, url: URL) {
    self.key = key
    self.url = url
  }

  func providerId() -> String { key }

  func load() -> Data {
    do {
      return try Data(contentsOf: url)
    } catch {
      NSLog("YandexMapKit could not load model %@: %@", key, String(describing: error))
      return Data()
    }
  }
}

class PlacemarkMapObjectController:
  NSObject,
  MapObjectController,
  YMKMapObjectTapListener,
  YMKMapObjectDragListener,
  YMKMapCameraListener
{
  private let internallyControlled: Bool
  public let placemark: YMKPlacemarkMapObject
  private var consumeTapEvents: Bool = false
  private var model: YMKModel?
  private var zoomLengths: [(zoom: Float, length: Float)] = []
  private var modelScale: Float?
  public weak var controller: YandexMapController?
  public let id: String

  public required init(
    parent: YMKBaseMapObjectCollection,
    params: [String: Any],
    controller: YandexMapController
  ) {
    var placemark: YMKPlacemarkMapObject? = nil
    let point = Utils.pointFromJson(params["point"] as! [String: NSNumber])

    if (parent is YMKClusterizedPlacemarkCollection) {
      placemark = (parent as! YMKClusterizedPlacemarkCollection).addPlacemark()
    }

    if (parent is YMKMapObjectCollection) {
      placemark = (parent as! YMKMapObjectCollection).addPlacemark()
    }

    self.placemark = placemark!
    self.id = params["id"] as! String
    self.controller = controller
    self.internallyControlled = false

    super.init()

    placemark!.userData = self.id
    placemark!.addTapListener(with: self)
    placemark!.setDragListenerWith(self)
    update(params)
  }

  public required init(
    placemark: YMKPlacemarkMapObject,
    params: [String: Any],
    controller: YandexMapController
  ) {
    self.placemark = placemark
    self.id = params["id"] as! String
    self.controller = controller
    self.internallyControlled = true

    super.init()

    placemark.userData = self.id
    placemark.addTapListener(with: self)
    placemark.setDragListenerWith(self)
    update(params)
  }

  public func update(_ params: [String: Any]) {
    if (!internallyControlled) {
      if let point = params["point"] as? [String: NSNumber] {
        placemark.geometry = Utils.pointFromJson(point)
      }
      if let isVisible = params["isVisible"] as? NSNumber {
        placemark.isVisible = isVisible.boolValue
      }
    }

    if let zIndex = params["zIndex"] as? NSNumber {
      placemark.zIndex = zIndex.floatValue
    }
    if let isDraggable = params["isDraggable"] as? NSNumber {
      placemark.isDraggable = isDraggable.boolValue
    }
    if let opacity = params["opacity"] as? NSNumber {
      placemark.opacity = opacity.floatValue
    }
    if let direction = params["direction"] as? NSNumber {
      placemark.direction = direction.floatValue
    }

    if params.keys.contains("text") {
      setText(params["text"] as? [String: Any])
    }
    if params.keys.contains("icon") {
      setIcon(params["icon"] as? [String: Any])
    }

    if let consumeTapEvents = params["consumeTapEvents"] as? NSNumber {
      self.consumeTapEvents = consumeTapEvents.boolValue
    }
  }

  public func remove() {
    stopScalingModel()
    if (internallyControlled) {
      return
    }

    placemark.parent.remove(with: placemark)
  }

  func onCameraPositionChanged(
    with map: YMKMap,
    cameraPosition: YMKCameraPosition,
    cameraUpdateReason: YMKCameraUpdateReason,
    finished: Bool
  ) {
    scaleModel(at: cameraPosition.zoom)
  }

  private func scaleModel(at zoom: Float) {
    guard let model, let first = zoomLengths.first, let last = zoomLengths.last else { return }
    var length = last.length
    if zoom <= first.zoom {
      length = first.length
    } else if let end = zoomLengths.firstIndex(where: { zoom <= $0.zoom }) {
      let a = zoomLengths[end - 1]
      let b = zoomLengths[end]
      length = a.length + (b.length - a.length) * (zoom - a.zoom) / (b.zoom - a.zoom)
    }
    if modelScale == length { return }
    modelScale = length
    let style = YMKModelStyle()
    style.scale = length
    style.unitType = .unit
    style.renderMode = .userModel
    model.modelStyle = style
  }

  private func stopScalingModel() {
    guard model != nil else { return }
    controller?.nativeMap.removeCameraListener(with: self)
    model = nil
    modelScale = nil
  }

  func onMapObjectDragStart(with mapObject: YMKMapObject) {
    controller!.mapObjectDragStart(id: id)
  }

  func onMapObjectDrag(with mapObject: YMKMapObject, point: YMKPoint) {
    controller!.mapObjectDrag(id: id, point: point)
  }

  func onMapObjectDragEnd(with mapObject: YMKMapObject) {
    controller!.mapObjectDragEnd(id: id)
  }

  func onMapObjectTap(with mapObject: YMKMapObject, point: YMKPoint) -> Bool {
    controller!.mapObjectTap(id: id, point: point)

    return consumeTapEvents
  }

  private func setText(_ text: [String: Any]?) {
    if (text == nil) {
      return
    }

    placemark.setTextWithText(text!["text"] as! String, style: getTextStyle(text!["style"] as! [String: Any]))
  }

  private func setIcon(_ icon: [String: Any]?) {
    if (icon == nil) {
      return
    }

    let iconType = icon!["type"] as! String

    stopScalingModel()
    if iconType == "model" {
      guard let asset = icon?["assetName"] as? String,
            let scale = icon?["zoomLengths"] as? [[NSNumber]],
            let controller,
            let url = Bundle.main.url(
              forResource: controller.pluginRegistrar.lookupKey(forAsset: asset),
              withExtension: nil
            ) else { return }
      let key = controller.pluginRegistrar.lookupKey(forAsset: asset)
      let model = placemark.useModel()
      self.model = model
      zoomLengths = scale.map { ($0[0].floatValue, $0[1].floatValue) }
      controller.nativeMap.addCameraListener(with: self)
      scaleModel(at: controller.nativeMap.cameraPosition.zoom)
      model.setDataWithGltfDataProvider(PlacemarkModelAsset(key: key, url: url), callback: {})
      return
    }

    if (iconType == "single") {
      let style = icon!["style"] as! [String: Any]
      let image = style["image"] as! [String: Any]

      placemark.setIconWith(getIconImage(image), style: getIconStyle(style))
    }

    if (iconType == "composite") {
      let compositeIcon = placemark.useCompositeIcon()
      let iconParts = icon!["iconParts"] as! [[String: Any]]

      for iconPart in iconParts {
        let style = iconPart["style"] as! [String: Any]
        let image = style["image"] as! [String: Any]
        let name = iconPart["name"] as! String

        compositeIcon.setIconWithName(name, image: getIconImage(image), style: getIconStyle(style))
      }
    }
  }

  private func getIconImage(_ image: [String: Any]) -> UIImage {
    let type = image["type"] as! String
    let defaultImage = UIImage()

    if (type == "fromAssetImage") {
      let assetName = controller!.pluginRegistrar.lookupKey(forAsset: image["assetName"] as! String)

      return UIImage(named: assetName) ?? defaultImage
    }

    if (type == "fromBytes") {
      let imageData = (image["rawImageData"] as! FlutterStandardTypedData).data

      return UIImage(data: imageData) ?? defaultImage
    }

    return defaultImage
  }

  private func getTextStyle(_ style: [String: Any]) -> YMKTextStyle {
    let textStyle = YMKTextStyle()

    if let color = style["color"] as? NSNumber {
      textStyle.color = Utils.uiColor(fromInt: color.int64Value)
    }

    if let outlineColor = style["outlineColor"] as? NSNumber {
      textStyle.outlineColor = Utils.uiColor(fromInt: outlineColor.int64Value)
    }

    textStyle.size = (style["size"] as! NSNumber).floatValue
    textStyle.offset = (style["offset"] as! NSNumber).floatValue
    textStyle.offsetFromIcon = (style["offsetFromIcon"] as! NSNumber).boolValue
    textStyle.textOptional = (style["textOptional"] as! NSNumber).boolValue
    textStyle.placement = YMKTextStylePlacement.init(rawValue: (style["placement"] as! NSNumber).uintValue)!

    return textStyle
  }

  private func getIconStyle(_ style: [String: Any]) -> YMKIconStyle {
    let iconStyle = YMKIconStyle()

    if let tappableArea = style["tappableArea"] as? [String: Any] {
      iconStyle.tappableArea = Utils.rectFromJson(tappableArea)
    }

    iconStyle.anchor = NSValue(cgPoint: Utils.rectPointFromJson(style["anchor"] as! [String: NSNumber]))
    iconStyle.zIndex = (style["zIndex"] as! NSNumber)
    iconStyle.scale = (style["scale"] as! NSNumber)
    iconStyle.visible = (style["isVisible"] as! NSNumber)
    iconStyle.flat = (style["isFlat"] as! NSNumber)
    iconStyle.rotationType = YMKRotationType.init(
      rawValue: (style["rotationType"] as! NSNumber).uintValue
    )!.rawValue as NSNumber

    return iconStyle
  }
}
