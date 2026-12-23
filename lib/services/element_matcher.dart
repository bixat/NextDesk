import 'native_bridge.dart';

/// Words that describe what kind of element it is rather than which one.
const _roleWords = <String, Set<String>>{
  'button': {'Button', 'PopUpButton', 'MenuButton', 'ToolbarButton'},
  'checkbox': {'CheckBox'},
  'field': {'TextField', 'SearchField', 'ComboBox', 'TextArea'},
  'textfield': {'TextField', 'SearchField', 'ComboBox'},
  'input': {'TextField', 'SearchField', 'ComboBox', 'TextArea'},
  'search': {'SearchField'},
  'link': {'Link'},
  'menu': {'MenuItem', 'MenuBarItem', 'MenuButton'},
  'tab': {'Tab', 'RadioButton'},
  'switch': {'Switch', 'CheckBox'},
  'toggle': {'Switch', 'CheckBox'},
  'slider': {'Slider'},
};

const _fillerWords = {
  'the', 'a', 'an', 'on', 'in', 'at', 'of', 'to', 'for', 'with', 'and',
  'icon', 'labeled', 'labelled', 'named', 'called', 'that', 'says', 'text',
  'item', 'element', 'option', 'box', 'top', 'bottom', 'left', 'right',
};

List<String> _words(String text) => text
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty)
    .toList();

/// Picks the element of [elements] that [description] names, when the match
/// is unambiguous: every meaningful word of the description is in the label,
/// the label has few extra words, and no other element matches as well.
/// Returns null when unsure, so the caller can fall back to vision.
UiElement? matchUiElement(String description, List<UiElement> elements) {
  final words = _words(description);
  final wantedRoles = <String>{
    for (final w in words) ...?_roleWords[w],
  };
  final nameWords = words
      // "search" names the element as well as its kind ("Search" field).
      .where((w) =>
          !_fillerWords.contains(w) &&
          (w == 'search' || !_roleWords.containsKey(w)))
      .toList();
  if (nameWords.isEmpty) return null;

  // Quoted text is the exact label, e.g. the "Save" button.
  final quoted = RegExp('["“\'](.+?)["”\']').firstMatch(description)?.group(1);

  UiElement? best;
  var bestScore = 0.0;
  var tie = false;
  for (final element in elements) {
    if (element.label.isEmpty) continue;
    final labelWords = _words(element.label);
    if (labelWords.isEmpty) continue;

    double score;
    if (quoted != null &&
        element.label.trim().toLowerCase() == quoted.trim().toLowerCase()) {
      score = 3;
    } else {
      final found = nameWords.where(labelWords.contains).length;
      if (found < nameWords.length) continue;
      // Penalise long labels that merely contain the words.
      score = 1 + nameWords.length / labelWords.length;
    }
    if (wantedRoles.isNotEmpty) {
      score += wantedRoles.contains(element.role) ? 0.5 : -0.5;
    }

    if (score > bestScore + 0.001) {
      best = element;
      bestScore = score;
      tie = false;
    } else if ((score - bestScore).abs() <= 0.001) {
      tie = true;
    }
  }

  if (best == null || tie || bestScore < 1.5) return null;
  return best;
}

/// The element under the screen point [x],[y]: the smallest one whose frame
/// contains it, preferring controls over containers. Null when none does.
UiElement? elementAt(int x, int y, List<UiElement> elements) {
  const containers = {'Window', 'Group', 'ScrollArea', 'SplitGroup', 'Toolbar',
      'MenuBar', 'Table', 'Outline', 'List', 'TabGroup', 'Unknown'};
  UiElement? best;
  int? bestArea;
  var bestIsControl = false;
  for (final e in elements) {
    if ((x - e.x).abs() * 2 > e.width || (y - e.y).abs() * 2 > e.height) {
      continue;
    }
    final isControl = !containers.contains(e.role);
    final area = e.width * e.height;
    if (best == null ||
        (isControl && !bestIsControl) ||
        (isControl == bestIsControl && area < bestArea!)) {
      best = e;
      bestArea = area;
      bestIsControl = isControl;
    }
  }
  return best;
}
