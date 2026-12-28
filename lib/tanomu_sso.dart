part of 'main.dart';

// Default off. No new sign-in path until the backend is explicitly enabled.
const _tanomuSsoEnabled = bool.fromEnvironment('TANOMU_SSO_ENABLED');
String? _tanomuPairCode;
Timer? _tanomuSsoTimer;
Timer? _tanomuRenewTimer;
bool _tanomuRenewing = false;
bool _tanomuNewSession = false;

Future<Map<String,dynamic>> _callTanomuSso(String action,String code) async {
  final token=await FirebaseAuth.instance.currentUser?.getIdToken();
  final headers=<String,String>{'Content-Type':'application/json'};
  if(token!=null)headers['Authorization']='Bearer $token';
  final response=await html.HttpRequest.request(
    'https://asia-northeast1-tanomu-app.cloudfunctions.net/inventorySsoRelay',
    method:'POST',requestHeaders:headers,sendData:jsonEncode({'data':{'action':action,if(code.isNotEmpty)'code':code}}));
  final parsed=jsonDecode(response.responseText??'');
  if(parsed is! Map||parsed['result'] is! Map)throw StateError('invalid response');
  return Map<String,dynamic>.from(parsed['result'] as Map);
}

Future<bool> _enforceSsoExpiry(User? user) async {
  _tanomuSsoTimer?.cancel();
  _tanomuRenewTimer?.cancel();
  if(user==null)return false;
  final result=await user.getIdTokenResult();
  if(result.claims?['tanomu_sso']!=true)return false;
  final deadline=result.claims?['tanomu_sso_until'];
  if(deadline is! num || deadline.toInt()<=DateTime.now().millisecondsSinceEpoch){
    await FirebaseAuth.instance.signOut();return false;
  }
  final uid=user.uid;
  Future<void> renew() async {
    if (_tanomuRenewing || FirebaseAuth.instance.currentUser?.uid != uid) return;
    _tanomuRenewing=true;
    try {
      final result=await _callTanomuSso('renew','');
      if(result['ok']!=true)throw StateError('denied');
    } catch (_) {
      // Fail closed on a denied renewal. Existing password sessions are unchanged.
      final current=FirebaseAuth.instance.currentUser;
      if(current?.uid==uid){await FirebaseAuth.instance.signOut();}
      _tanomuRenewTimer?.cancel();
    } finally {_tanomuRenewing=false;}
  }
  await renew();
  if(FirebaseAuth.instance.currentUser?.uid!=uid)return false;
  _tanomuRenewTimer=Timer.periodic(const Duration(seconds:50),(_)=>unawaited(renew()));
  _tanomuSsoTimer=Timer(Duration(milliseconds:deadline.toInt()-DateTime.now().millisecondsSinceEpoch),() async {
    final current=FirebaseAuth.instance.currentUser;
    if(current?.uid==uid){
      try {
        final claims=(await current!.getIdTokenResult()).claims;
        if(claims?['tanomu_sso']==true)await FirebaseAuth.instance.signOut();
      } catch (_) { if (_tanomuNewSession) await FirebaseAuth.instance.signOut(); }
    }
  });
  return true;
}

Future<bool> _initializeTanomuSso() async {
  if(!_tanomuSsoEnabled || !kIsWeb)return false;
  final auth=FirebaseAuth.instance;
  final old=await auth.authStateChanges().first;
  final raw=js.context['__TANOMU_SSO_FRAGMENT__'];
  js.context['__TANOMU_SSO_FRAGMENT__']=null;
  if(raw is String){
    try {
      final params=Uri.splitQueryString(raw);
      final code=params['tanomu_sso'], mode=params['mode'];
      if(code!=null&&RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(code)){
        if(mode=='pair')_tanomuPairCode=code;
        if(mode=='launch'){
          final result=await _callTanomuSso('launch',code);
          final uid=result['uid'],token=result['customToken'];
          if(uid is! String)throw StateError('invalid response');
          if(old!=null && old.uid!=uid)throw StateError('different current account');
          if(result['alreadySignedIn']==true){
            if(old==null||old.uid!=uid)throw StateError('invalid existing account');
          } else {
            if(token is! String)throw StateError('missing token');
            await auth.setPersistence(Persistence.SESSION);
            _tanomuNewSession=true;
            await auth.signInWithCustomToken(token);
            if(auth.currentUser?.uid!=uid ||
                (await auth.currentUser!.getIdTokenResult()).claims?['tanomu_sso']!=true){
              throw StateError('wrong session');
            }
          }
        }
      }
    } catch (_) {
      if(_tanomuNewSession){
        await auth.signOut();
        await auth.setPersistence(Persistence.LOCAL);
        _tanomuNewSession=false;
      }
      // Ordinary sign in is still available.
    }
  }
  try{return await _enforceSsoExpiry(auth.currentUser);}
  catch(_){
    if(_tanomuNewSession)await auth.signOut();
    // Do not enable persistent cache when SSO session status is unknown.
    return true;
  }
}

class _TanomuPairPage extends StatefulWidget {
  const _TanomuPairPage();
  @override
  State<_TanomuPairPage> createState()=>_TanomuPairPageState();
}
class _TanomuPairPageState extends State<_TanomuPairPage> {
  final _email=TextEditingController();
  final _password=TextEditingController();
  String _message='';
  bool _busy=false;
  @override void dispose(){_email.dispose();_password.dispose();super.dispose();}
  Future<void> _pair() async {
    final code=_tanomuPairCode,email=_email.text.trim();
    if(code==null||email.isEmpty||_busy||_password.text.isEmpty)return;
    setState(()=>_busy=true);
    try{
      final auth=FirebaseAuth.instance;
      // Authenticate the explicitly entered inventory account using the normal
      // Firebase password flow; the broker still verifies the exact pilot UID.
      await auth.setPersistence(Persistence.LOCAL);
      final credential=await auth.signInWithEmailAndPassword(email:email,password:_password.text);
      _password.clear();
      final user=credential.user;
      if(user==null||user.uid!=auth.currentUser?.uid)throw StateError('invalid account');
      _tanomuNewSession=false;
      await user.getIdToken(true);
      final result=await _callTanomuSso('pair',code);
      if(result['paired']!=true)throw StateError('denied');
      _tanomuPairCode=null;
      if(mounted)setState(()=>_message='本人確認が完了しました。TANOMUへ戻って連携を確定してください。');
    }catch(_){if(mounted)setState(()=>_message='ログインまたは連携ができませんでした。入力したアカウントをご確認ください。');}
    finally{if(mounted){_password.clear();setState(()=>_busy=false);}}
  }
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('TANOMUログイン連携')),
    body:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:440),child:ListView(shrinkWrap:true,padding:const EdgeInsets.all(16),children:[
      const Text('連携する在庫管理アカウントのメールアドレスとパスワードを入力してください。権限は変更されません。'),
      const SizedBox(height:12),
      Text('現在のアカウント: ${FirebaseAuth.instance.currentUser?.email??''}'),
      TextField(controller:_email,keyboardType:TextInputType.emailAddress,autocorrect:false,autofillHints:const [AutofillHints.username],decoration:const InputDecoration(labelText:'在庫管理のメールアドレス')),
      TextField(controller:_password,obscureText:true,autofillHints:const [AutofillHints.password],decoration:const InputDecoration(labelText:'在庫管理のパスワード')),
      FilledButton(onPressed:_busy||_tanomuPairCode==null?null:_pair,child:const Text('本人確認して連携')),
      Text(_message),
    ]))),
  );
}
