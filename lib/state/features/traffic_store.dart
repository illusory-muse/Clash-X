import 'package:flutter/foundation.dart';

class TrafficStore extends ChangeNotifier {
  static const _samples = 20;

  int get up => upHistory.last;
  int get down => downHistory.last;
  int upTotal = 0;
  int downTotal = 0;
  List<int> upHistory = List.filled(_samples, 0);
  List<int> downHistory = List.filled(_samples, 0);

  void reset() {
    upTotal = downTotal = 0;
    upHistory = List.filled(_samples, 0);
    downHistory = List.filled(_samples, 0);
    notifyListeners();
  }

  void accept(Map<String, dynamic> event) {
    if (event case {'up': num upload, 'down': num download}) {
      final uploaded = event['upTotal'];
      final downloaded = event['downTotal'];
      final nextUpTotal = uploaded is num ? uploaded.toInt() : upTotal;
      final nextDownTotal = downloaded is num ? downloaded.toInt() : downTotal;
      final nextUp = [...upHistory.skip(1), upload.toInt()];
      final nextDown = [...downHistory.skip(1), download.toInt()];
      if (upTotal == nextUpTotal &&
          downTotal == nextDownTotal &&
          listEquals(upHistory, nextUp) &&
          listEquals(downHistory, nextDown)) {
        return;
      }
      upHistory = nextUp;
      downHistory = nextDown;
      upTotal = nextUpTotal;
      downTotal = nextDownTotal;
      notifyListeners();
    }
  }
}
