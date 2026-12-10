# פניות לוגיסטיות — מערכת למטריקס

מערכת שנכנסת למטריקס כמו כל מערכת שנוספה ממסך הבית (כמו "ניהול פרויקטים").
התיקייה הזו עצמאית לגמרי — שום דבר בתיקייה `hebet-project` לא שונה.

## איך זה מתחבר למטריקס

| נושא | איך זה עובד |
|---|---|
| **הוספה** | מסך הבית של המטריקס (מנהל) ← הוספת מערכת ← בוחרים את `dist\logistical-issues-user-<גרסה>.zip`. המטריקס פורס אותו ל-`Data\systems\sys-…\files` ופותח את `index.html`. |
| **עדכון גרסה** | בכרטיס המערכת ← עדכון גרסה ← בוחרים zip חדש. המטריקס מחליף רק את הדפים; **הנתונים נשארים** (`Data\system-data\<id>`). מספר הגרסה נקרא מ-`version.json`. |
| **זיהוי משתמש** | `assets/js/identity.js`. בתוך המטריקס: `/api/whoami` — חשבון ה-Windows וה-displayName מ-Active Directory, אותו שם שמוצג ב-SharePoint ("עדן בן ארי - ז"י/…"). כשהדף נפתח מאתר SharePoint: `/_api/web/currentuser`. הסדר והכתובת ב-`config.js`. |
| **שמירת נתונים** | הקוד כותב ל-`localStorage` (`assets/js/store.js`). במטריקס השרת מזריק את `matrix-storage.js`, שמעביר הכול לתיקיית המטריקס — משותף לכל המשתמשים, עם גיבויים. לנתונים יש מספר פורמט (`SCHEMA`) כדי שגרסה עתידית תשדרג אותם. |
| **מסך טעינה** | `matrix-boot.js` מוזרק אוטומטית ע"י המטריקס — אין צורך בקוד. |

## מבנה

```
index.html            מסך הבית
version.json          מספר הגרסה (מקור יחיד)
icon.svg              הסמל בכרטיס במסך הבית של המטריקס
assets/js/config.js   הרשימות: תחום, משרד, נושא (לכל תחום אפשר משרדים ונושאים משלו: officesByDomain / topicsByDomain; אותו בלוק גם בצד המנהל) + הגדרות זיהוי
assets/js/identity.js זיהוי המשתמש (מטריקס / SharePoint)
assets/js/store.js    שכבת נתונים (פניות)
assets/js/app.js      הזרימה: תחום ← משרד ← נושא
dev/serve.ps1         שרת פיתוח מחוץ למטריקס (מדמה /api/whoami)
tools/pack.ps1        בניית ה-zip למטריקס
```

## פיתוח

```powershell
powershell -ExecutionPolicy Bypass -File dev\serve.ps1 -MockName "עדן בן ארי - הבט/מנהל רשת"
```
ואז לפתוח http://127.0.0.1:18790/ (בלי `-MockName` — המשתמש המחובר ל-Windows).

## גרסה חדשה

```powershell
powershell -ExecutionPolicy Bypass -File tools\pack.ps1 -Version 1.1
```
מעדכן את `version.json` ובונה `dist\logistical-issues-user-1.1.zip`, מוכן ל"עדכון גרסה" במטריקס.
