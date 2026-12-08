package com.unact.yandexmapkit;

import androidx.annotation.NonNull;

import com.yandex.mapkit.directions.driving.Action;
import com.yandex.mapkit.directions.driving.Annotation;
import com.yandex.mapkit.directions.driving.DrivingRoute;
import com.yandex.mapkit.directions.driving.DrivingSection;
import com.yandex.mapkit.directions.driving.DrivingSession;
import com.yandex.mapkit.directions.driving.Flags;
import com.yandex.mapkit.directions.driving.Lane;
import com.yandex.mapkit.directions.driving.LaneDirection;
import com.yandex.mapkit.directions.driving.LaneSign;
import com.yandex.mapkit.directions.driving.Weight;
import com.yandex.mapkit.geometry.PolylinePosition;
import com.yandex.mapkit.navigation.JamSegment;
import com.yandex.runtime.Error;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import io.flutter.plugin.common.MethodChannel;

public class YandexDrivingListener implements DrivingSession.DrivingRouteListener  {
  private final MethodChannel.Result result;

  public YandexDrivingListener(MethodChannel.Result result) {
    this.result = result;
  }

  @Override
  public void onDrivingRoutes(@NonNull List<DrivingRoute> list) {
    List<Map<String, Object>> resultRoutes = new ArrayList<>();
    for (DrivingRoute route : list) {
      Weight weight = route.getMetadata().getWeight();
      Map<String, Object> resultWeight = new HashMap<>();
      resultWeight.put("time", Utils.localizedValueToJson(weight.getTime()));
      resultWeight.put("timeWithTraffic", Utils.localizedValueToJson(weight.getTimeWithTraffic()));
      resultWeight.put("distance", Utils.localizedValueToJson(weight.getDistance()));
      Map<String, Object> resultMetadata = new HashMap<>();
      resultMetadata.put("weight", resultWeight);

      Map<String, Object> resultRoute = new HashMap<>();
      resultRoute.put("polyline", Utils.polylineToJson(route.getGeometry()));
      resultRoute.put("metadata", resultMetadata);
      Flags flags = route.getMetadata().getFlags();
      resultRoute.put("hasTolls", flags.getHasTolls());
      resultRoute.put("hasFerries", flags.getHasFerries());
      resultRoute.put("hasUnpavedRoads", flags.getHasUnpavedRoads());
      List<String> jamTypes = new ArrayList<>();
      for (JamSegment segment : route.getJamSegments()) {
        jamTypes.add(segment.getJamType().name());
      }
      resultRoute.put("jamTypes", jamTypes);
      resultRoute.put("maneuverPositions", maneuverPositions(route));
      resultRoute.put("outgoingStreetNames", outgoingStreetNames(route));
      addFirstUTurn(route, resultRoute);
      resultRoute.put("routeLaneSigns", routeLaneSigns(route));

      resultRoutes.add(resultRoute);
    }

    Map<String, Object> resultMap = new HashMap<>();
    resultMap.put("routes", resultRoutes);

    result.success(resultMap);
  }

  private List<Double> maneuverPositions(DrivingRoute route) {
    List<Double> positions = new ArrayList<>();
    for (DrivingSection section : route.getSections()) {
      Action action = section.getMetadata().getAnnotation().getAction();
      if (action == null) continue;
      switch (action) {
        case SLIGHT_LEFT:
        case SLIGHT_RIGHT:
        case LEFT:
        case RIGHT:
        case HARD_LEFT:
        case HARD_RIGHT:
        case FORK_LEFT:
        case FORK_RIGHT:
        case UTURN_LEFT:
        case UTURN_RIGHT:
        case ENTER_ROUNDABOUT:
        case LEAVE_ROUNDABOUT:
        case EXIT_LEFT:
        case EXIT_RIGHT:
          PolylinePosition begin = section.getGeometry().getBegin();
          positions.add(begin.getSegmentIndex() + begin.getSegmentPosition());
          break;
        default:
          break;
      }
    }
    return positions;
  }


  private Map<Double, String> outgoingStreetNames(DrivingRoute route) {
    Map<Double, String> names = new HashMap<>();
    for (DrivingSection section : route.getSections()) {
      Annotation annotation = section.getMetadata().getAnnotation();
      String name = annotation.getToponym();
      Action action = annotation.getAction();
      if (name == null || name.trim().isEmpty() || action == null) continue;
      switch (action) {
        case SLIGHT_LEFT:
        case SLIGHT_RIGHT:
        case LEFT:
        case RIGHT:
        case HARD_LEFT:
        case HARD_RIGHT:
        case FORK_LEFT:
        case FORK_RIGHT:
        case UTURN_LEFT:
        case UTURN_RIGHT:
        case LEAVE_ROUNDABOUT:
        case EXIT_LEFT:
        case EXIT_RIGHT:
          PolylinePosition begin = section.getGeometry().getBegin();
          names.put(begin.getSegmentIndex() + begin.getSegmentPosition(), name.trim());
          break;
        default:
          break;
      }
    }
    return names;
  }

  private void addFirstUTurn(DrivingRoute route, Map<String, Object> resultRoute) {
    for (DrivingSection section : route.getSections()) {
      PolylinePosition begin = section.getGeometry().getBegin();
      Action action = section.getMetadata().getAnnotation().getAction();
      if (action == Action.UTURN_LEFT || action == Action.UTURN_RIGHT) {
        resultRoute.put("firstUTurnIndex", begin.getSegmentIndex());
        resultRoute.put("firstUTurnSegmentOffset", begin.getSegmentPosition());
        resultRoute.put("firstUTurnRight", action == Action.UTURN_RIGHT);
        return;
      }
      if (begin.getSegmentIndex() == 0 && begin.getSegmentPosition() == 0) continue;
      if (action == null || action == Action.STRAIGHT || action == Action.UNKNOWN) continue;
      break;
    }
  }

  @Override
  public void onDrivingRoutesError(@NonNull Error error) {
    result.success(Utils.errorToJson(error));
  }

  private List<Object> routeLaneSigns(DrivingRoute route) {
    List<Double> maneuvers = maneuverPositions(route);
    List<Object> result = new ArrayList<>();
    for (LaneSign sign : route.getLaneSigns()) {
      double position = routePosition(sign.getPosition());
      int index = java.util.Collections.binarySearch(maneuvers, position);
      if (index < 0) index = -index - 1;
      if (index >= maneuvers.size()) continue;
      List<Object> lanes = new ArrayList<>();
      boolean hasRecommendation = false;
      for (Lane lane : sign.getLanes()) {
        List<String> directions = new ArrayList<>();
        for (LaneDirection direction : lane.getDirections()) directions.add(direction.name());
        LaneDirection highlighted = lane.getHighlightedDirection();
        boolean recommended = highlighted != null && lane.getDirections().contains(highlighted);
        hasRecommendation |= recommended;
        lanes.add(java.util.Arrays.asList(directions, recommended, recommended));
      }
      if (hasRecommendation) {
        result.add(java.util.Arrays.asList(position, maneuvers.get(index), lanes));
      }
    }
    return result;
  }

  private double routePosition(PolylinePosition position) {
    return position.getSegmentIndex() + position.getSegmentPosition();
  }
}
