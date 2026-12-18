import 'package:flutter/material.dart';

import '../../ime/ime_controller.dart';
import '../../ime/ime_mode.dart';
import '../theme/kirakara_theme.dart';
import 'candidate_bar.dart';
import 'handwriting_pad.dart';
import 'touch_keyboard_layout.dart';

class KaraokeInputPanel extends StatelessWidget {
  const KaraokeInputPanel({
    super.key,
    required this.activeTab,
    required this.placeholder,
    required this.controller,
    required this.searchFocusNode,
    required this.imeController,
    required this.onTab,
    required this.onSearch,
    this.tabs = const ['歌名', '歌手', '分类'],
  });

  final String activeTab;
  final String placeholder;
  final TextEditingController controller;
  final FocusNode searchFocusNode;
  final ImeController imeController;
  final List<String> tabs;
  final ValueChanged<String> onTab;
  final VoidCallback onSearch;

  static const _letters = [
    'A',
    'B',
    'C',
    'D',
    'E',
    'F',
    'G',
    'H',
    'I',
    'J',
    'K',
    'L',
    'M',
    'N',
    'O',
    'P',
    'Q',
    'R',
    'S',
    'T',
    'U',
    'V',
    'W',
    'X',
    'Y',
    'Z',
    '退格',
    '清空',
    '空格',
    '搜索',
  ];
  static const _dialKeys = [
    '1',
    '2',
    '3',
    '4',
    '5',
    '6',
    '7',
    '8',
    '9',
    '退格',
    '0',
    '搜索',
  ];
  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: _panelDecoration(),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(4),
              decoration: KiraDecorations.recessed(
                color: KiraColors.bg,
                borderColor: KiraColors.borderSubtle,
                radius: KiraRadii.md,
              ),
              child: Row(
                children: [
                  for (final tab in tabs)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Material(
                          color: activeTab == tab
                              ? KiraColors.red
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(KiraRadii.sm),
                          child: InkWell(
                            onTap: () => onTab(tab),
                            borderRadius: BorderRadius.circular(KiraRadii.sm),
                            hoverColor: activeTab == tab
                                ? null
                                : KiraColors.surface2,
                            child: Container(
                              height: 48,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                borderRadius:
                                    BorderRadius.circular(KiraRadii.sm),
                                border: Border.all(
                                  color: activeTab == tab
                                      ? const Color(0x2eFFFFFF)
                                      : Colors.transparent,
                                ),
                              ),
                              child: Text(
                                tab,
                                style: TextStyle(
                                  color: activeTab == tab
                                      ? Colors.white
                                      : KiraColors.textSecondary,
                                  fontSize: 19,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 58,
              child: TextField(
                controller: controller,
                focusNode: searchFocusNode,
                onSubmitted: (_) => onSearch(),
                decoration: InputDecoration(
                  hintText: placeholder,
                  hintStyle: const TextStyle(
                    color: KiraColors.muted,
                    fontWeight: FontWeight.w500,
                  ),
                  prefixIcon:
                      const Icon(Icons.search, color: KiraColors.muted),
                  filled: true,
                  fillColor: KiraColors.bg,
                  contentPadding: EdgeInsets.zero,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(KiraRadii.md),
                    borderSide: const BorderSide(color: KiraColors.line),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(KiraRadii.md),
                    borderSide: const BorderSide(color: KiraColors.line),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(KiraRadii.md),
                    borderSide:
                        const BorderSide(color: KiraColors.accentBorder),
                  ),
                ),
                style: const TextStyle(
                  color: KiraColors.cream,
                  fontSize: 20,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const Spacer(),
            AnimatedBuilder(
              animation: imeController,
              builder: (context, _) {
                final composition = imeController.composition;
                return CandidateBar(
                  preedit: composition.preedit,
                  candidates: composition.candidates,
                  errorMessage: composition.errorMessage,
                  onCandidateSelected: imeController.commitCandidate,
                );
              },
            ),
            AnimatedBuilder(
              animation: imeController,
              builder: (context, _) {
                if (imeController.mode == ImeMode.handwriting) {
                  return HandwritingPad(
                    onRecognize: imeController.recognizeHandwritingStrokes,
                    onClear: imeController.clearComposition,
                    onBackspace: imeController.backspaceSearchText,
                    clearRevision: imeController.handwritingClearRevision,
                  );
                }
                if (imeController.mode == ImeMode.numeric) {
                  return Center(
                    child: SizedBox(
                      width: 276,
                      child: TouchKeyboardLayout(
                        keys: _dialKeys,
                        crossAxisCount: 3,
                        onKey: _handleKey,
                      ),
                    ),
                  );
                }
                return TouchKeyboardLayout(keys: _letters, onKey: _handleKey);
              },
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.only(top: 12),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: KiraColors.borderSubtle)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final mode in imeController.availableModes) ...[
                    AnimatedBuilder(
                      animation: imeController,
                      builder: (context, _) {
                        final selected = imeController.mode == mode;
                        return TextButton(
                          onPressed: () => imeController.setMode(mode),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            backgroundColor: selected
                                ? KiraColors.amberSoft
                                : Colors.transparent,
                            foregroundColor:
                                selected ? KiraColors.amber : KiraColors.muted,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(KiraRadii.sm),
                            ),
                          ),
                          child: Text(
                            mode.label,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        );
                      },
                    ),
                    if (mode != imeController.availableModes.last)
                      const SizedBox(width: 4),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _handleKey(String key) {
    searchFocusNode.unfocus();
    if (key == '搜索') {
      imeController.commitRaw().then((_) => onSearch());
      return;
    }
    imeController.handleKeyboardKey(key);
  }
}

BoxDecoration _panelDecoration() => KiraDecorations.panel();
