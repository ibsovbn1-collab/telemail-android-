import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:enough_mail/enough_mail.dart';
import 'package:cryptography/cryptography.dart';

void main() => runApp(const TeleMailApp());

class TeleMailApp extends StatelessWidget {
  const TeleMailApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TeleMail',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF1D4ED8),
      ),
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: const DualEmailLoginScreen(),
    );
  }
}

class CryptoService {
  final _cipher = AesGcm.with256bits();

  Future<SecretKey> _deriveKey(String groupEmail, String groupSecret) async {
    final hash = await Sha256().hash(utf8.encode('$groupEmail::$groupSecret'));
    return SecretKey(hash.bytes);
  }

  Future<String> encryptText(String plainText, String groupEmail, String groupSecret) async {
    final key = await _deriveKey(groupEmail, groupSecret);
    final box = await _cipher.encrypt(utf8.encode(plainText), secretKey: key);
    return base64Encode(box.concatenation());
  }

  Future<String> decryptText(String cipherBase64, String groupEmail, String groupSecret) async {
    final key = await _deriveKey(groupEmail, groupSecret);
    final bytes = base64Decode(cipherBase64.trim());
    final box = SecretBox.fromConcatenation(
      bytes,
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
    );
    return utf8.decode(await _cipher.decrypt(box, secretKey: key));
  }
}

class ChatMessage {
  final String sender;
  final String text;
  final DateTime time;
  final bool isMe;
  ChatMessage({required this.sender, required this.text, required this.time, required this.isMe});
}

class MailService {
  final String personalEmail;
  final String personalAppPassword;
  final String groupEmail;
  final String groupSecret;
  final _crypto = CryptoService();
  final _imapClient = ImapClient(isLogEnabled: false);
  final _controller = StreamController<List<ChatMessage>>.broadcast();
  final List<ChatMessage> _messages = [];
  Timer? _pollTimer;
  bool _fetching = false;

  Stream<List<ChatMessage>> get messagesStream => _controller.stream;

  MailService({
    required this.personalEmail,
    required this.personalAppPassword,
    required this.groupEmail,
    required this.groupSecret,
  });

  Future<void> connectAndListen() async {
    await _imapClient.connectToServer('imap.gmail.com', 993, isSecure: true);
    await _imapClient.login(personalEmail, personalAppPassword);
    await _imapClient.selectInbox();
    await _fetchRecent();
    _pollTimer = Timer.periodic(const Duration(seconds: 8), (_) => _fetchRecent());
  }

  Future<void> _fetchRecent() async {
    if (_fetching) return;
    _fetching = true;
    try {
      final res = await _imapClient.fetchRecentMessages(messageCount: 30, criteria: 'BODY.PEEK[]');
      final loaded = <ChatMessage>[];
      for (final msg in res.messages) {
        if (msg.getHeaderValue('X-TeleMail-Group') != groupEmail) continue;
        final body = msg.decodeTextPlainPart() ?? '';
        try {
          final plain = await _crypto.decryptText(body, groupEmail, groupSecret);
          final sender = msg.fromEmail ?? 'Unknown';
          loaded.add(ChatMessage(
            sender: sender,
            text: plain,
            time: msg.decodeDate() ?? DateTime.now(),
            isMe: sender.toLowerCase() == personalEmail.toLowerCase(),
          ));
        } catch (_) {}
      }
      _messages
        ..clear()
        ..addAll(loaded);
      if (!_controller.isClosed) {
        _controller.add(List.unmodifiable(_messages));
      }
    } finally {
      _fetching = false;
    }
  }

  Future<void> sendMessage(String text) async {
    final encrypted = await _crypto.encryptText(text, groupEmail, groupSecret);
    final smtp = SmtpClient('telemail_client', isLogEnabled: false);
    await smtp.connectToServer('smtp.gmail.com', 465, isSecure: true);
    await smtp.ehlo();
    await smtp.authenticate(personalEmail, personalAppPassword, AuthMechanism.plain);
    final builder = MessageBuilder.prepareMultipartAlternativeMessage(
      plainText: encrypted,
      htmlText: '<pre>$encrypted</pre>',
    )
      ..from = [MailAddress(null, personalEmail)]
      ..to = [MailAddress(null, groupEmail)]
      ..subject = 'TeleMail Message'
      ..setHeader('X-TeleMail-Version', '1.0')
      ..setHeader('X-TeleMail-Group', groupEmail);
    await smtp.sendMessage(builder.buildMimeMessage());
    await smtp.quit();
    _messages.add(ChatMessage(sender: personalEmail, text: text, time: DateTime.now(), isMe: true));
    if (!_controller.isClosed) {
      _controller.add(List.unmodifiable(_messages));
    }
  }

  Future<void> dispose() async {
    _pollTimer?.cancel();
    await _imapClient.logout();
    await _controller.close();
  }
}

class DualEmailLoginScreen extends StatefulWidget {
  const DualEmailLoginScreen({super.key});
  @override
  State<DualEmailLoginScreen> createState() => _DualEmailLoginScreenState();
}

class _DualEmailLoginScreenState extends State<DualEmailLoginScreen> {
  final _personalCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _groupCtrl = TextEditingController();
  final _secretCtrl = TextEditingController();
  bool _loading = false;
  String? _error;

  Future<void> _connect() async {
    setState(() { _loading = true; _error = null; });
    final service = MailService(
      personalEmail: _personalCtrl.text.trim(),
      personalAppPassword: _passCtrl.text.trim(),
      groupEmail: _groupCtrl.text.trim(),
      groupSecret: _secretCtrl.text.trim(),
    );
    try {
      await service.connectAndListen();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ChatScreen(mailService: service)));
    } catch (e) {
      setState(() => _error = 'تعذر الاتصال: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.mark_email_read_outlined, size: 56, color: Color(0xFF1D4ED8)),
              const SizedBox(height: 16),
              Text('تسجيل الدخول عبر الإيميلين', style: Theme.of(context).textTheme.headlineSmall, textAlign: TextAlign.center),
              const SizedBox(height: 24),
              TextField(controller: _personalCtrl, decoration: const InputDecoration(labelText: '١. إيميل التسجيل الشخصي', border: OutlineInputBorder())),
              const SizedBox(height: 12),
              TextField(controller: _passCtrl, obscureText: true, decoration: const InputDecoration(labelText: 'كلمة مرور التطبيق (App Password)', border: OutlineInputBorder())),
              const SizedBox(height: 20),
              TextField(controller: _groupCtrl, decoration: const InputDecoration(labelText: '٢. إيميل المجموعة المشترك', border: OutlineInputBorder())),
              const SizedBox(height: 12),
              TextField(controller: _secretCtrl, obscureText: true, decoration: const InputDecoration(labelText: 'الرمز السري لتشفير المجموعة', border: OutlineInputBorder())),
              if (_error != null) ...[const SizedBox(height: 12), Text(_error!, style: const TextStyle(color: Colors.red))],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _loading ? null : _connect,
                child: _loading ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('دخول إلى محادثة الأصدقاء'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ChatScreen extends StatefulWidget {
  final MailService mailService;
  const ChatScreen({super.key, required this.mailService});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _msgCtrl = TextEditingController();
  bool _sending = false;

  Future<void> _send() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty || _sending) return;
    _msgCtrl.clear();
    setState(() => _sending = true);
    try { await widget.mailService.sendMessage(text); } finally { if (mounted) setState(() => _sending = false); }
  }

  @override
  void dispose() { widget.mailService.dispose(); _msgCtrl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('غرفة الأصدقاء (${widget.mailService.groupEmail})', style: const TextStyle(fontSize: 16))),
      body: Column(
        children: [
          Expanded(
            child: StreamBuilder<List<ChatMessage>>(
              stream: widget.mailService.messagesStream,
              builder: (context, snap) {
                final msgs = snap.data ?? [];
                if (msgs.isEmpty) return const Center(child: Text('لا توجد رسائل مشفرة بعد. ابدأ المحادثة!'));
                return ListView.builder(
                  padding: const EdgeInsets.all(14),
                  itemCount: msgs.length,
                  itemBuilder: (context, i) {
                    final m = msgs[i];
                    return Align(
                      alignment: m.isMe ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: m.isMe ? const Color(0xFF1D4ED8) : const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!m.isMe) Text(m.sender, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF1E3A8A))),
                            Text(m.text, style: TextStyle(color: m.isMe ? Colors.white : Colors.black87)),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _msgCtrl,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: 'اكتب رسالتك المشفرة...',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(onPressed: _sending ? null : _send, icon: const Icon(Icons.send)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
