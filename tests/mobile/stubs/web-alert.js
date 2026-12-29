// Alert.alert de react-native-web ne fait rien : ici, une alerte à boutons devient une
// confirmation du navigateur (acceptée par Playwright). OK déclenche le dernier bouton qui
// n'est pas « cancel », Annuler le bouton « cancel ». Sert à la confirmation de livraison
// du livreur.
const { Alert } = require('react-native-web');

Alert.alert = (title, message, buttons = [{ text: 'OK' }]) => {
  const cancel = buttons.find((button) => button.style === 'cancel');
  const action = [...buttons].reverse().find((button) => button.style !== 'cancel');
  const accepted = globalThis.confirm([title, message].filter(Boolean).join('\n\n'));
  (accepted ? action : cancel)?.onPress?.();
};
