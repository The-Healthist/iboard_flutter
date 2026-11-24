import 'package:flutter/material.dart';
import 'package:iboard_app/pages/main_page.dart';
import 'package:iboard_app/providers/advertisement_provider.dart';
import 'package:iboard_app/providers/announcement_provider.dart';
import 'package:iboard_app/providers/announcement_carousel_provider.dart';
import 'package:iboard_app/providers/app_data_provider.dart';
import 'package:iboard_app/providers/state_provider.dart'; // Added CarouselStateProvider import
import 'package:iboard_app/providers/ad_top_carousel_provider.dart'; // Added TopAdCarouselProvider import
import 'package:iboard_app/providers/ad_full_carousel_provider.dart';
import 'package:iboard_app/providers/rthk_news_provider.dart';
import 'package:iboard_app/providers/app_update_provider.dart'; // 添加应用更新Provider导入
import 'package:iboard_app/providers/printer_provider.dart'; // 添加打印機提供者導入
import 'package:iboard_app/providers/payment_provider.dart'; // 添加支付提供者導入
import 'package:iboard_app/providers/receipt_printer_provider.dart'; // 添加小票打印機提供者導入
import 'package:iboard_app/managers/file_manager.dart';
import 'package:iboard_app/utils/device_id_util.dart';
import 'package:iboard_app/utils/memory_manager.dart'; // 添加内存管理器导入

import 'package:provider/provider.dart';
import 'pages/mainscreen_page.dart';
import 'pages/fullscreen_ads_page.dart';
import 'pages/settings_page.dart';
import 'pages/carousel_settings_page.dart'; // 添加轮播设置頁面导入
import 'pages/live_monitor_webview_page.dart'; // 添加WebView監控頁面導入
import 'providers/arrear_provider.dart'; // 添加欠费provider导入
import 'providers/weather_provider.dart'; // 添加天气provider导入
import 'package:logger/logger.dart';

import 'dart:async';

final Logger _logger = Logger();

void main() {
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();

    // 启动内存监控
    MemoryManager().startMonitoring();

    runApp(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (context) => AppDataProvider(
                // baseUrl: 'http://test.iboard.skylinedances.com'),
                // baseUrl: 'http://117.72.193.54:10031'),
                baseUrl: 'http://39.108.49.167:10031'),
          ),
          Provider<FileManager>(
            create: (context) => FileManager(),
          ),
          ChangeNotifierProvider<AnnouncementProvider>(
            create: (context) {
              final appDataProvider =
                  Provider.of<AppDataProvider>(context, listen: false);
              final fileManager =
                  Provider.of<FileManager>(context, listen: false);
              return AnnouncementProvider(
                appDataProvider.apiClient,
                appDataProvider,
                fileManager,
              );
            },
          ),
          ChangeNotifierProvider<AdvertisementProvider>(
            create: (context) {
              final appDataProvider =
                  Provider.of<AppDataProvider>(context, listen: false);
              return AdvertisementProvider(
                appDataProvider.apiClient,
                appDataProvider,
                fileManager: context.read<FileManager>(),
              );
            },
          ),
          ChangeNotifierProvider(create: (_) => CarouselStateProvider()),
          ChangeNotifierProvider(create: (_) => TopAdCarouselProvider()),
          ChangeNotifierProvider<AnnouncementCarouselProvider>(
            create: (context) {
              final announcementProvider = AnnouncementCarouselProvider();
              final appDataProvider =
                  Provider.of<AppDataProvider>(context, listen: false);
              announcementProvider.setAppDataProvider(appDataProvider);
              return announcementProvider;
            },
          ),
          ChangeNotifierProvider<FullscreenAdProvider>(
            create: (context) {
              final appDataProvider =
                  Provider.of<AppDataProvider>(context, listen: false);
              return FullscreenAdProvider(appDataProvider,
                  videoPool: context
                      .read<TopAdCarouselProvider>()
                      .preciseVideoPoolManager);
            },
          ),
          ChangeNotifierProvider<WeatherProvider>(
            create: (context) {
              final weatherProvider = WeatherProvider();
              final appDataProvider =
                  Provider.of<AppDataProvider>(context, listen: false);
              // 设置AppDataProvider引用
              weatherProvider.setAppDataProvider(appDataProvider);
              // 初始化底部轮播
              weatherProvider.initializeBottomCarousel();
              // 初始化当前天气卡片轮播
              weatherProvider.initializeCurrentWeatherCardCarousel();
              return weatherProvider;
            },
          ),
          ChangeNotifierProvider<RthkNewsProvider>(
            create: (context) {
              final appDataProvider =
                  Provider.of<AppDataProvider>(context, listen: false);
              return RthkNewsProvider(appDataProvider.apiClient);
            },
          ),
          ChangeNotifierProvider<ArrearProvider>(
            create: (context) {
              final appDataProvider =
                  Provider.of<AppDataProvider>(context, listen: false);
              return ArrearProvider(
                apiClient: appDataProvider.apiClient,
                appDataProvider: appDataProvider,
              );
            },
          ),
          ChangeNotifierProvider<AppUpdateProvider>(
            create: (context) => AppUpdateProvider(
              appVersionLoader:
                  context.read<AppDataProvider>().apiClient.getAppVersion,
            ),
          ),
          ChangeNotifierProvider<PrinterProvider>(
            create: (context) {
              return PrinterProvider();
            },
          ),
          ChangeNotifierProvider<PaymentNotifier>(
            create: (context) {
              final appDataProvider =
                  Provider.of<AppDataProvider>(context, listen: false);
              final paymentNotifier = PaymentNotifier();
              paymentNotifier.setApiClient(appDataProvider.apiClient);
              return paymentNotifier;
            },
          ),
          ChangeNotifierProvider<ReceiptPrinterNotifier>(
            create: (context) {
              final receiptPrinter = ReceiptPrinterNotifier();
              // 初始化小票打印機
              receiptPrinter.initializePrinter();
              return receiptPrinter;
            },
          ),
        ],
        child: const MyApp(),
      ),
    );
  }, (error, stack) {
    _logger.e('Uncaught error: $error', error: error, stackTrace: stack);
  });
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'iBoard App',
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
      ),
      home: const HomePage(),
      routes: {
        '/main': (context) => const MainPage(),
        '/announcement': (context) => const AnnouncementPage(),
        '/fullscreen-ads': (context) => const FullscreenAdsPage(),
        '/settings': (context) => const SettingsPage(),
        '/carousel-settings': (context) => const CarouselSettingsPage(),
        '/live-monitor-webview': (context) => const LiveMonitorWebViewPage(),
      },
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  HomePageState createState() => HomePageState();
}

class HomePageState extends State<HomePage> {
  bool _cacheReady = false;
  AppDataProvider? _appData;
  AppUpdateProvider? _updates;
  Timer? _loginRetry;
  bool _onlineTasksStarted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_boot());
    });
  }

  Future<void> _attempt(String name, Future<void> Function() task) async {
    try {
      await task();
    } catch (error, stack) {
      _logger.w(name, error: error, stackTrace: stack);
    }
  }

  Future<void> _boot() async {
    final app = _appData = context.read<AppDataProvider>();
    final ads = context.read<AdvertisementProvider>();
    final notices = context.read<AnnouncementProvider>();
    final arrears = context.read<ArrearProvider>();
    final weather = context.read<WeatherProvider>();
    final noticesCarousel = context.read<AnnouncementCarouselProvider>();
    final printer = context.read<PrinterProvider>();
    app.setArrearProvider(arrears);
    app.setCarouselStateProvider(context.read<CarouselStateProvider>());
    noticesCarousel.setArrearProvider(arrears);
    noticesCarousel.setHomeButtonCallback(
        () => noticesCarousel.jumpToAnnouncementIndex(0));
    notices.setCarouselProvider(noticesCarousel);
    ads.setCarouselProviders(
      topAdCarouselProvider: context.read<TopAdCarouselProvider>(),
      fullscreenAdProvider: context.read<FullscreenAdProvider>(),
    );
    _updates = context.read<AppUpdateProvider>();
    await Future.wait([
      _attempt(
          'device cache', () => app.initializeFromCache(loadQrCodes: false)),
      _attempt('ad cache', () => ads.cacheReady),
      _attempt('notice cache', () => notices.cacheReady),
      _attempt('arrear cache', arrears.loadFromCache),
    ]).timeout(const Duration(seconds: 2), onTimeout: () => <void>[]);
    if (!mounted) return;
    noticesCarousel.updateCarouselList(notices.getCarouselAnnouncements());
    setState(() => _cacheReady = true);

    // Let the first main screen paint before starting optional network work.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      app.addListener(_applyUpdateInterval);
      _applyUpdateInterval();
      weather.startPeriodicUpdate(interval: const Duration(minutes: 120));
      weather.startWarningPeriodicUpdate(interval: const Duration(minutes: 15));
      unawaited(
          _attempt('weather refresh', weather.fetchAllWeatherDataWithWarnings));
      unawaited(_connect(app, ads, notices, arrears, printer));
    });
  }

  void _applyUpdateInterval() {
    final minutes = _appData?.deviceSettings?.appUpdateDuration ?? 60;
    _updates?.startPeriodicUpdateCheck(
        interval: Duration(minutes: minutes > 0 ? minutes : 60));
  }

  Future<void> _connect(
      AppDataProvider app,
      AdvertisementProvider ads,
      AnnouncementProvider notices,
      ArrearProvider arrears,
      PrinterProvider printer) async {
    var connected = false;
    await _attempt('device login', () async {
      final id = await DeviceIdUtil()
          .generateUniqueDeviceId()
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      await app.initialize(deviceId: id, throwOnLoginFailure: true);
      connected = app.isLoggedIn && app.error == null;
    });
    if (!mounted) return;
    if (app.deviceSettings != null && !_onlineTasksStarted) {
      _onlineTasksStarted = true;
      ads.startPeriodicUpdate();
      notices.startPeriodicUpdate();
      arrears.startPeriodicUpdate(
          updateIntervalMinutes:
              app.deviceSettings?.arrearageUpdateDuration ?? 1);
      unawaited(_attempt('arrears refresh', () async {
        await arrears.fetchFeeData();
      }));
      unawaited(_attempt('printer cache', () async {
        printer.setApiClient(app.apiClient);
        await printer.initialize(probeService: false);
        if (printer.orangePiIp.isEmpty &&
            app.deviceSettings?.orangePiIp.isNotEmpty == true) {
          await printer.initialize(
              orangePiIp: app.deviceSettings!.orangePiIp, probeService: false);
        }
        if (mounted && printer.orangePiIp.isNotEmpty) {
          await printer.startPeriodicHealthCheck(
              interval: const Duration(minutes: 30));
        }
      }));
    }
    if (connected) {
      app.startPeriodicLogin();
      app.startPeriodicHealthCheck();
      unawaited(_attempt('ad refresh', ads.fetchAdvertisements));
      unawaited(_attempt('notice refresh', notices.fetchNotices));
    } else {
      _loginRetry = Timer(const Duration(seconds: 45), () {
        if (mounted) unawaited(_connect(app, ads, notices, arrears, printer));
      });
    }
  }

  @override
  void dispose() {
    _loginRetry?.cancel();
    _appData?.removeListener(_applyUpdateInterval);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _cacheReady
      ? const MainPage()
      : const Scaffold(body: Center(child: CircularProgressIndicator()));
}
