import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:iboard_app/providers/printer_provider.dart';
import 'package:iboard_app/models/announcement_model.dart';
import 'package:iboard_app/models/printer_model.dart';
import 'package:provider/provider.dart';
import 'package:logger/logger.dart';
import 'package:iboard_app/providers/app_data_provider.dart';

/// 增強版列印對話框 - 支持完整打印參數設置
class SimplePrintDialogEnhanced extends StatefulWidget {
  final AnnouncementModel announcement;
  final String? localFilePath;

  const SimplePrintDialogEnhanced({
    super.key,
    required this.announcement,
    this.localFilePath,
  });

  @override
  SimplePrintDialogEnhancedState createState() =>
      SimplePrintDialogEnhancedState();
}

class SimplePrintDialogEnhancedState extends State<SimplePrintDialogEnhanced> {
  final Logger _logger = Logger();
  PrinterProvider? _printerProvider;

  List<PrinterInfo> _printers = [];
  PrinterInfo? _selectedPrinter;
  bool _isLoading = true;
  final TextEditingController _codeController = TextEditingController();
  bool _hasCodeError = false;

  // 打印參數
  int _copies = 1;
  String _colorMode = 'color';
  bool _duplex = false;
  String _duplexType = 'long-edge';
  int _totalPages = 0;

  Timer? _autoCloseTimer;
  bool _isPrinting = false;
  static final _activePrints = <String>{};
  String _printKey(PrinterInfo printer) =>
      'pending_print_${printer.ipAddress}_${widget.announcement.id}_${widget.announcement.file.id}';
  String? _printStatus; // 打印狀態消息
  bool _printSuccess = false; // 打印是否成功

  @override
  void initState() {
    super.initState();
    _printerProvider = Provider.of<PrinterProvider>(context, listen: false);
    _initializeDialog();
    _getTotalPages();

    // 30秒後自動關閉對話框（如果未開始打印）
    _autoCloseTimer = Timer(const Duration(seconds: 30), () {
      if (mounted && !_isPrinting && Navigator.of(context).canPop()) {
        FocusScope.of(context).unfocus();
        Future.delayed(const Duration(milliseconds: 100), () {
          if (mounted && Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _autoCloseTimer?.cancel();
    _codeController.dispose();
    super.dispose();
  }

  ///1, 初始化對話框 - 直接從香橙派獲取打印機列表
  Future<void> _initializeDialog() async {
    try {
      if (_printerProvider != null) {
        // 確保香橙派IP已配置
        final orangePiIp = _printerProvider!.orangePiIp;
        if (orangePiIp.isEmpty) {
          _logger.w(' 香橙派IP未配置，嘗試從設備設置獲取');
          final appDataProvider =
              Provider.of<AppDataProvider>(context, listen: false);
          final settingsIp = appDataProvider.deviceSettings?.orangePiIp ?? '';

          if (settingsIp.isNotEmpty) {
            _logger.i(' 從設備設置獲取香橙派IP: $settingsIp');
            await _printerProvider!.updateOrangePiIp(settingsIp);
          } else {
            _logger.e(' 無法獲取香橙派IP地址');
            setState(() {
              _isLoading = false;
            });
            return;
          }
        }

        // 直接從香橙派獲取打印機列表
        try {
          _logger.i(' 正在從香橙派獲取打印機列表...');
          await _printerProvider!
              .refreshPrinters()
              .timeout(const Duration(seconds: 5));

          _printers = _printerProvider!.printers;
          _selectedPrinter = _printers.isNotEmpty ? _printers.first : null;

          _logger.i(' 成功獲取 ${_printers.length} 個打印機');
        } on TimeoutException {
          _logger.w(' 獲取打印機列表超時 (5s)');
          _printers = [];
          _selectedPrinter = null;
        } catch (e) {
          _logger.e(' 獲取打印機列表失敗: $e');
          _printers = [];
          _selectedPrinter = null;
        }
      }

      setState(() {
        _isLoading = false;
      });

      _logger.i(' 列印對話框初始化完成，載入 ${_printers.length} 個列印機');
    } catch (e) {
      setState(() {
        _isLoading = false;
      });
      _logger.e('初始化列印對話框失敗: $e');
    }
  }

  ///2, 獲取PDF總頁數
  Future<void> _getTotalPages() async {
    if (widget.localFilePath == null) return;

    try {
      final file = File(widget.localFilePath!);
      if (!await file.exists()) return;

      final bytes = await file.readAsBytes();
      final pdfString = String.fromCharCodes(bytes);

      // 簡單解析PDF頁數
      final matches = RegExp(r'/Type\s*/Page[^s]').allMatches(pdfString);
      setState(() {
        _totalPages = matches.length;
      });

      _logger.i(' PDF總頁數: $_totalPages');
    } catch (e) {
      _logger.w('獲取PDF頁數失敗: $e');
      setState(() {
        _totalPages = 0;
      });
    }
  }

  ///3, 開始列印 - 完整流程（使用Base64打印）
  Future<void> _startPrint() async {
    if (_isPrinting) return;
    if (widget.localFilePath == null) {
      setState(() {
        _hasCodeError = true;
      });
      return;
    }

    if (_selectedPrinter == null) {
      setState(() {
        _hasCodeError = true;
      });
      return;
    }

    try {
      final appDataProvider =
          Provider.of<AppDataProvider>(context, listen: false);
      final expected =
          appDataProvider.deviceSettings?.printPassWord ?? '1090119';
      final input = _codeController.text.trim();

      if (input.isEmpty || input != expected) {
        _logger.w(' 列印密碼驗證失敗');
        setState(() {
          _hasCodeError = true;
        });
        return;
      }

      _logger.i(' 列印密碼驗證成功');

      // 保存打印參數
      final selectedPrinter = _selectedPrinter!;
      final copies = _copies;
      final colorMode = _colorMode;
      final duplex = _duplex;
      final duplexType = _duplexType;
      final totalPages = _totalPages;

      _logger.i(
          ' [打印流程] 準備打印: printer=${selectedPrinter.displayName}, copies=$copies, color=$colorMode, duplex=$duplex, pages=$totalPages');

      // 標記為正在打印
      setState(() {
        _isPrinting = true;
        _printStatus = null; // 清除之前的狀態
      });

      // 取消30秒自動關閉（將在打印完成後自動關閉）
      _autoCloseTimer?.cancel();

      // 在後台執行打印流程
      _executePrintInBackground(
        selectedPrinter,
        copies,
        colorMode,
        duplex,
        duplexType,
        totalPages,
      );
    } catch (e) {
      _logger.e('打印流程啟動失敗: $e');
    }
  }

  ///4, 在後台執行完整打印流程（優化版）
  void _executePrintInBackground(
    PrinterInfo printer,
    int copies,
    String colorMode,
    bool duplex,
    String duplexType,
    int totalPages,
  ) {
    final key = _printKey(printer);
    if (!_activePrints.add(key)) {
      setState(() {
        _isPrinting = false;
        _printStatus = '同一文件已有作業處理中';
      });
      return;
    }
    unawaited(() async {
      final api = _printerProvider;
      SharedPreferences? prefs;
      String? reference;
      int? jobId;
      int? submittedAt;
      try {
        prefs = await SharedPreferences.getInstance();
        final pending = prefs.getStringList(key);
        if (pending != null && pending.length >= 3) {
          reference = pending[0];
          jobId = int.tryParse(pending[1]);
          submittedAt = int.tryParse(pending[2]);
        } else {
          if (!await _checkOrangePiHealth()
              .timeout(const Duration(seconds: 8))) {
            throw StateError('打印服務暫不可用');
          }
          if (!mounted) return;
          final path = widget.localFilePath!;
          final title = widget.announcement.title;
          final file = File(path);
          if (!await file.exists()) throw StateError('找不到 PDF 文件');
          if (await file.length() > 20 * 1024 * 1024)
            throw StateError('文件過大，請聯絡管理員打印');
          final body = await compute(_readPrintPayload, path)
              .timeout(const Duration(seconds: 20));
          if (!mounted) return;
          submittedAt = DateTime.now().millisecondsSinceEpoch;
          final ref = 'iBoard-$submittedAt';
          if (!await prefs.setStringList(key, [ref, '', '$submittedAt'])) {
            throw StateError('無法記錄打印作業');
          }
          if (!mounted) {
            await prefs.remove(key);
            return;
          }
          reference = ref;
          setState(() => _printStatus = '正在送出打印作業…');
          final response = await api
              ?.printPdfBase64(
                printerIp: printer.ipAddress,
                base64Data: body,
                filename: '$ref.pdf',
                title: '$ref $title',
                settings: PrintSettings(
                    copies: copies,
                    colorMode: colorMode,
                    media: 'a4',
                    duplex: duplex,
                    duplexType: duplex ? duplexType : null),
              )
              .timeout(const Duration(seconds: 35));
          if (response != null && !response.success) {
            await prefs.remove(key);
            reference = null;
            throw StateError(
                response.message.isEmpty ? '打印服務拒絕了作業' : response.message);
          }
          jobId = response?.cupsJobId;
          if (jobId != null)
            await prefs.setStringList(key, [ref, '$jobId', '$submittedAt']);
        }

        if (!mounted) return;
        // Look up the assigned id or the unique title we submitted. Never
        // assume a different job that appeared on a shared printer is ours.
        var status = 'unknown';
        for (var i = 0; i < (pending == null ? 6 : 1) && mounted; i++) {
          final jobs = await _getAllJobs(printer.ipAddress)
              .timeout(const Duration(seconds: 8));
          jobId ??= _jobByReference(jobs, reference);
          if (jobId != null) {
            await prefs
                .setStringList(key, [reference, '$jobId', '$submittedAt']);
            status = printerJobStateFromJobs(jobs, jobId);
          }
          if (const {'completed', 'canceled', 'cancelled', 'aborted', 'failed'}
              .contains(status)) break;
          if (pending == null && i < 5)
            await Future<void>.delayed(const Duration(seconds: 3));
        }
        final done = const {
          'completed',
          'canceled',
          'cancelled',
          'aborted',
          'failed'
        }.contains(status);
        if (done) await prefs.remove(key);
        if (mounted)
          setState(() {
            _printSuccess = status == 'completed';
            _printStatus = status == 'completed'
                ? '作業 $jobId 已完成'
                : done
                    ? '作業 $jobId 已結束（$status）'
                    : '打印結果待確認：${jobId ?? reference}。再次點擊將查詢原作業。';
          });
        if (done) {
          await _sendPrintCallback(
              printer, status == 'completed', status, null);
          if (mounted) _scheduleAutoClose(10);
        }
      } catch (error) {
        if (mounted)
          setState(() {
            _printSuccess = false;
            _printStatus = reference == null
                ? '無法打印：$error'
                : '打印結果待確認：${jobId ?? reference}。再次點擊將查詢原作業。';
          });
      } finally {
        _activePrints.remove(key);
        if (mounted) setState(() => _isPrinting = false);
      }
    }());
  }

  int? _jobByReference(Map<String, dynamic> jobs, String reference) {
    for (final entry in jobs.entries) {
      final job = _mapFromObject(entry.value);
      if (job == null) continue;
      final title =
          job['title'] ?? job['job_name'] ?? job['job-name'] ?? job['name'];
      if (title?.toString().split(' ').first == reference) {
        return _intFromObject(job['cups_job_id']) ??
            _intFromObject(job['job_id']);
      }
    }
    return null;
  }

  ///4a, 調度自動關閉
  void _scheduleAutoClose(int seconds) {
    _autoCloseTimer?.cancel();
    _autoCloseTimer = Timer(Duration(seconds: seconds), () {
      if (mounted && Navigator.of(context).canPop()) {
        // 先讓輸入框失焦,避免鍵盤/焦點問題導致無法關閉
        FocusScope.of(context).unfocus();
        // 稍微延遲確保失焦完成
        Future.delayed(const Duration(milliseconds: 100), () {
          if (mounted && Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        });
      }
    });
  }

  ///5, 檢查香橙派健康狀態
  Future<bool> _checkOrangePiHealth() async {
    try {
      return await _printerProvider?.checkServiceHealth() ?? false;
    } catch (e) {
      _logger.e(' [健康檢查] 失敗: $e');
      return false;
    }
  }

  ///7, 獲取所有作業
  Future<Map<String, dynamic>> _getAllJobs(String printerIp) async {
    try {
      final allJobs = await _printerProvider?.getPrintJobs(printerIp);
      return normalizePrinterJobsById(allJobs?['jobs']);
    } catch (e) {
      return {};
    }
  }

  ///10a, 發送打印回調（帶墨盒信息）
  Future<void> _sendPrintCallback(
    PrinterInfo printer,
    bool success,
    String? reason,
    String? markerLevels,
  ) async {
    try {
      _logger.i('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      _logger.i(' [打印回調] 準備上報打印結果');
      _logger.i('   打印機: ${printer.displayName} (${printer.ipAddress})');
      _logger.i('   結果: ${success ? " 成功" : " 失敗"}');
      if (reason != null && reason.isNotEmpty) {
        _logger.i('   原因: $reason');
      }
      if (markerLevels != null && markerLevels.isNotEmpty) {
        _logger.i('   墨盒信息: $markerLevels');
      }

      await _printerProvider?.printCallbackWithMarkerLevels(
        printer.ipAddress,
        success,
        reason,
        markerLevels,
      );

      _logger.i(' [打印回調] 上報成功');
      _logger.i('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
    } catch (e) {
      _logger.e(' [打印回調] 失敗: $e');
      _logger.i('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      child: Dialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
        child: Container(
          width: 450,
          constraints: const BoxConstraints(maxHeight: 700),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 標題欄
              Container(
                padding: const EdgeInsets.all(16),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(8),
                    topRight: Radius.circular(8),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: Theme.of(context).primaryColor,
                        shape: BoxShape.circle,
                      ),
                      child: const Center(
                        child: Icon(Icons.print, color: Colors.white, size: 16),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '列印文件',
                        style: TextStyle(
                          color: Colors.black,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                        tooltip: '關閉',
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(context).pop()),
                  ],
                ),
              ),

              // 內容區域
              Flexible(
                child: _isLoading
                    ? const SizedBox(
                        height: 150,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // 文件信息
                            _buildFileInfo(),
                            const SizedBox(height: 20),

                            // 打印機選擇
                            _buildPrinterSelection(),
                            const SizedBox(height: 16),

                            // 打印參數設置
                            _buildPrintSettings(),
                            const SizedBox(height: 16),

                            // 列印密碼
                            _buildPasswordInput(),

                            // 打印狀態顯示
                            if (_printStatus != null) ...[
                              const SizedBox(height: 16),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: _printSuccess
                                      ? Colors.green.shade50
                                      : Colors.orange.shade50,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: _printSuccess
                                        ? Colors.green.shade200
                                        : Colors.orange.shade200,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      _printSuccess
                                          ? Icons.check_circle
                                          : Icons.info_outline,
                                      color: _printSuccess
                                          ? Colors.green.shade700
                                          : Colors.orange.shade700,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _printStatus!,
                                        style: TextStyle(
                                          color: _printSuccess
                                              ? Colors.green.shade700
                                              : Colors.orange.shade700,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
              ),

              // 按鈕區域
              if (!_isLoading) _buildActionButtons(),
            ],
          ),
        ),
      ),
    );
  }

  ///10, 構建文件信息
  Widget _buildFileInfo() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.picture_as_pdf, color: Colors.red, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.announcement.title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  _totalPages > 0 ? 'PDF 文件 · $_totalPages 頁' : 'PDF 文件',
                  style: TextStyle(
                    color: Colors.grey.shade600,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  ///11, 構建打印機選擇
  Widget _buildPrinterSelection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '選擇列印機:',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(8),
          ),
          child: DropdownButton<PrinterInfo>(
            value: _printers.any((p) => p.id == _selectedPrinter?.id)
                ? _selectedPrinter
                : null,
            hint: const Text('請選擇列印機'),
            isExpanded: true,
            underline: const SizedBox(),
            items: _printers.map((printer) {
              return DropdownMenuItem<PrinterInfo>(
                value: printer,
                child: Row(
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      decoration: const BoxDecoration(
                        color: Colors.blue,
                        shape: BoxShape.circle,
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.print,
                          color: Colors.white,
                          size: 12,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        printer.displayName,
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
            onChanged: (PrinterInfo? value) {
              setState(() {
                _selectedPrinter = value;
              });
            },
          ),
        ),
        if (_printers.isEmpty)
          Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.blue.shade50,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, color: Colors.blue.shade600, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '未找到列印機',
                    style: TextStyle(
                      color: Colors.blue.shade700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  ///12, 構建打印參數設置
  Widget _buildPrintSettings() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '列印設置:',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
        const SizedBox(height: 12),

        // 份數
        Row(
          children: [
            const SizedBox(
              width: 80,
              child: Text('份數:', style: TextStyle(fontSize: 13)),
            ),
            Expanded(
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.remove),
                    onPressed:
                        _copies > 1 ? () => setState(() => _copies--) : null,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                  Container(
                    width: 50,
                    alignment: Alignment.center,
                    child: Text('$_copies',
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add),
                    onPressed:
                        _copies < 99 ? () => setState(() => _copies++) : null,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 顏色模式
        Row(
          children: [
            const SizedBox(
              width: 80,
              child: Text('顏色:', style: TextStyle(fontSize: 13)),
            ),
            Expanded(
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'color', label: Text('彩色')),
                  ButtonSegment(value: 'monochrome', label: Text('黑白')),
                ],
                selected: {_colorMode},
                onSelectionChanged: (Set<String> selection) {
                  setState(() {
                    _colorMode = selection.first;
                  });
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 雙面打印
        Row(
          children: [
            const SizedBox(
              width: 80,
              child: Text('雙面:', style: TextStyle(fontSize: 13)),
            ),
            Expanded(
              child: Row(
                children: [
                  Switch(
                    value: _duplex,
                    onChanged: (value) {
                      setState(() {
                        _duplex = value;
                      });
                    },
                  ),
                  Text(_duplex ? '開啟' : '關閉',
                      style: const TextStyle(fontSize: 13)),
                  if (_duplex) ...[
                    const SizedBox(width: 16),
                    DropdownButton<String>(
                      value: _duplexType,
                      items: const [
                        DropdownMenuItem(
                          value: 'long-edge',
                          child: Text('長邊翻轉', style: TextStyle(fontSize: 13)),
                        ),
                        DropdownMenuItem(
                          value: 'short-edge',
                          child: Text('短邊翻轉', style: TextStyle(fontSize: 13)),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() {
                            _duplexType = value;
                          });
                        }
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 頁碼範圍（顯示）
        Row(
          children: [
            const SizedBox(
              width: 80,
              child: Text('頁碼:', style: TextStyle(fontSize: 13)),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                _totalPages > 0 ? '1-$_totalPages (共 $_totalPages 頁)' : '全部',
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),

        const SizedBox(height: 8),

        // 固定 A4
        Row(
          children: [
            const SizedBox(
              width: 80,
              child: Text('紙張:', style: TextStyle(fontSize: 13)),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Text('A4', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
      ],
    );
  }

  ///13, 構建密碼輸入
  Widget _buildPasswordInput() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '列印密碼:',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _codeController,
          obscureText: true,
          textInputAction: TextInputAction.done,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            hintText: '請輸入列印碼',
            isDense: true,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          onChanged: (_) {
            if (_hasCodeError) {
              setState(() {
                _hasCodeError = false;
              });
            }
          },
        ),
        SizedBox(
          height: 20,
          child: Visibility(
            visible: _hasCodeError,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '請輸入正確的列印密碼',
                style: TextStyle(
                  color: Colors.red.shade700,
                  fontSize: 14,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  ///14, 構建操作按鈕
  Widget _buildActionButtons() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(8),
          bottomRight: Radius.circular(8),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          const SizedBox(width: 12),
          ElevatedButton(
            onPressed: _isPrinting ? null : _startPrint,
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).primaryColor,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: _isPrinting
                ? const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor:
                              AlwaysStoppedAnimation<Color>(Colors.white),
                        ),
                      ),
                      SizedBox(width: 8),
                      Text('打印中...'),
                    ],
                  )
                : const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.print, size: 18),
                      SizedBox(width: 8),
                      Text('開始列印'),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

Future<String> _readPrintPayload(String path) async =>
    base64Encode(await File(path).readAsBytes());

@visibleForTesting
Map<String, dynamic> normalizePrinterJobsById(Object? jobsValue) {
  final jobs = <String, dynamic>{};

  if (jobsValue is Map) {
    for (final entry in jobsValue.entries) {
      final job = _mapFromObject(entry.value);
      if (job != null) {
        jobs[entry.key.toString()] = job;
      }
    }
    return jobs;
  }

  if (jobsValue is List) {
    for (var index = 0; index < jobsValue.length; index++) {
      final job = _mapFromObject(jobsValue[index]);
      if (job == null) continue;

      final jobId = _intFromObject(job['cups_job_id']) ??
          _intFromObject(job['job_id']) ??
          index;
      jobs[jobId.toString()] = job;
    }
  }

  return jobs;
}

@visibleForTesting
String printerJobStateFromJobs(Map<String, dynamic> jobs, int cupsJobId) {
  for (final entry in jobs.entries) {
    final job = _mapFromObject(entry.value);
    if (job == null) continue;

    if (_intFromObject(job['cups_job_id']) == cupsJobId ||
        _intFromObject(job['job_id']) == cupsJobId) {
      if (_boolFromObject(job['completed'])) {
        return 'completed';
      }

      final stateCode = _intFromObject(job['state_code']);
      if (stateCode == 9) return 'completed';
      if (stateCode == 5) return 'processing';
      return job['status']?.toString() ?? 'unknown';
    }
  }
  return 'unknown';
}

@visibleForTesting
int? findNewPrinterJobId(Set<String> oldJobIds, Map<String, dynamic> newJobs) {
  for (final entry in newJobs.entries) {
    if (oldJobIds.contains(entry.key)) continue;

    final job = _mapFromObject(entry.value);
    if (job == null) continue;

    return _intFromObject(job['cups_job_id']) ?? _intFromObject(job['job_id']);
  }
  return null;
}

Map<String, dynamic>? _mapFromObject(Object? value) {
  if (value is Map<String, dynamic>) {
    return value;
  }
  if (value is Map) {
    return value.map((key, value) => MapEntry(key.toString(), value));
  }
  return null;
}

int? _intFromObject(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool _boolFromObject(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    return normalized == 'true' || normalized == '1' || normalized == 'yes';
  }
  return false;
}
