// Administration retirée de l'application PC.
//
// L'administration d'Askaria se fait exclusivement depuis le panneau web
// (/admin), protégé par la combinaison secrète puis la MFA. Le serveur
// refuse désormais tout jeton `access` sur les routes d'administration et
// répond 404 sur ces chemins, y compris pour un compte admin.
