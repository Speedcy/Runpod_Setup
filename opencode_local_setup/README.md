1. Déplacer ton launcher

Par exemple :

mkdir -p ~/.local/bin
mv /chemin/vers/opencode_launcher.sh ~/.local/bin/opencode_launcher
chmod +x ~/.local/bin/opencode_launcher

Tu peux supprimer l'extension .sh : la commande sera simplement :

opencode_launcher
2. Ajouter ~/.local/bin au PATH

Sur Ubuntu avec Bash :

echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
source ~/.bashrc

Si tu utilises Zsh :

echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc

Tu peux vérifier :

which opencode_launcher

Tu devrais obtenir quelque chose comme :

/home/ton_user/.local/bin/opencode_launcher
3. Le launcher peut être placé n'importe où

Une petite subtilité : si tu veux conserver ton opencode_launcher.sh dans un répertoire spécifique plutôt que le déplacer, tu peux créer un lien symbolique :

ln -s /chemin/absolu/vers/opencode_launcher.sh ~/.local/bin/opencode_launcher

C'est probablement ce que je te conseille si tu as un dossier dédié à tes scripts.

Par exemple :

~/scripts/opencode_launcher.sh
        │
        │ symlink
        ▼
~/.local/bin/opencode_launcher
        │
        ▼
      PATH

Tu pourras alors lancer :

opencode_launcher

depuis absolument n'importe quel répertoire, par exemple :

cd ~/projets/mon-projet
opencode_launcher

ou :

cd /tmp
opencode_launcher

ou même :

cd ~/Documents
opencode_launcher

Le script sera toujours trouvé.
