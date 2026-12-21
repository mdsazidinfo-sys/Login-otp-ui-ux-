# Setup

1. `flutter pub add flutter_web_auth_2 font_awesome_flutter http`
2. main.dart: `theme: ThemeData(fontFamily: 'Georgia', fontFamilyFallback: const ['serif'])` (serif font),
   and use `HttpAuthDelegate(baseUrl: 'http://10.0.2.2:3000')` instead of any demo delegate.
3. AndroidManifest.xml, inside `<application>`:

```xml
<activity android:name="com.linusu.flutter_web_auth_2.CallbackActivity" android:exported="true">
  <intent-filter android:label="flutter_web_auth_2">
    <action android:name="android.intent.action.VIEW"/>
    <category android:name="android.intent.category.DEFAULT"/>
    <category android:name="android.intent.category.BROWSABLE"/>
    <data android:scheme="duet"/>
  </intent-filter>
</activity>
```

4. server/.env (then `npm install && npm start`):

```
JWT_SECRET=long-random-text
SMTP_HOST=smtp.gmail.com
SMTP_PORT=587
SMTP_USER=you@gmail.com
SMTP_PASS=gmail-app-password
PUBLIC_URL=https://your-public-https-address
GOOGLE_ID=
GOOGLE_SECRET=
FACEBOOK_ID=
FACEBOOK_SECRET=
GITHUB_ID=
GITHUB_SECRET=
TWITTER_ID=
TWITTER_SECRET=
```

Each provider's redirect URL: `PUBLIC_URL/auth/oauth/<google|facebook|github|twitter>/callback`.
For X, also enable "Request email from users". For social login, set the app's baseUrl to PUBLIC_URL.
