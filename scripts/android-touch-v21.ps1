param([string]$ClientDirectory = 'upstream')
$ErrorActionPreference = 'Stop'

function Update-ClientFile([string]$path, [System.Collections.IDictionary]$replacements) {
    $file = Join-Path $ClientDirectory $path
    $source = (Get-Content $file -Raw).Replace("`r`n", "`n")
    foreach ($before in $replacements.Keys) {
        if (!$source.Contains($before)) { throw "Android: no se encontró un bloque esperado en $path" }
        $source = $source.Replace($before, $replacements[$before])
    }
    Set-Content $file $source -Encoding utf8NoBOM -NoNewline
}

Update-ClientFile 'Client.Main/Controls/WalkableWorldControl.cs' ([ordered]@{
    '            CalculateMouseTilePos();' = @'
            var game = MuGame.Instance;
            var touchPosition = OperatingSystem.IsAndroid() && game.Touch.Count > 0
                ? game.Touch[0].Position
                : (Vector2?)null;
            var actionPointer = touchPosition.HasValue ? game.UiMouseState : game.Mouse;
            CalculateMouseTilePos(touchPosition ?? game.MouseInBackBuffer, actionPointer.LeftButton);
'@
    'MuGame.Instance.Mouse.LeftButton == ButtonState.Pressed &&' = 'actionPointer.LeftButton == ButtonState.Pressed &&'
    'if (MuGame.Instance.Mouse.LeftButton == ButtonState.Released)' = 'if (actionPointer.LeftButton == ButtonState.Released)'
    'private void CalculateMouseTilePos()' = 'private void CalculateMouseTilePos(Vector2 currentMousePos, ButtonState button)'
    '            var currentMousePos = MuGame.Instance.MouseInBackBuffer;' = ''
    'bool isButtonHeld = MuGame.Instance.Mouse.LeftButton == ButtonState.Pressed;' = 'bool isButtonHeld = button == ButtonState.Pressed;'
})

Update-ClientFile 'Client.Main/Controls/UI/Game/Hud/Classic/VirtualJoystickControl.cs' ([ordered]@{
    '        private const int ProjectTiles = 8;' = '        private int ProjectTiles => OperatingSystem.IsAndroid() ? 2 : 8;'
})

Update-ClientFile 'Client.Main/Scenes/GameScene/GameSceneHotkeys.cs' ([ordered]@{
    '        private void ToggleCharacterInfo(HotkeyContext context)' = @'
        internal void ToggleTouchCharacter() => ToggleCharacterInfo(default);
        internal void ToggleTouchMap() => ToggleMiniMap(default);

        private void ToggleCharacterInfo(HotkeyContext context)
'@
})

Update-ClientFile 'Client.Main/Scenes/GameScene.cs' ([ordered]@{
    '        public PauseMenuControl PauseMenu => _pauseMenu;' = @'
        public PauseMenuControl PauseMenu => _pauseMenu;

        internal void ToggleTouchCharacter() => _hotkeys?.ToggleTouchCharacter();
        internal void ToggleTouchMap() => _hotkeys?.ToggleTouchMap();
'@
    '                _classicJoystick.Visible = classic;' = '                _classicJoystick.Visible = classic || OperatingSystem.IsAndroid();'
    '                _classicJoystick.Interactive = classic;' = '                _classicJoystick.Interactive = _classicJoystick.Visible;'
    '                _classicTouchMenu.Visible = classic;' = '                _classicTouchMenu.Visible = classic || OperatingSystem.IsAndroid();'
    '                _classicTouchMenu.Interactive = classic;' = '                _classicTouchMenu.Interactive = _classicTouchMenu.Visible;'
    "if (!classic)`n                    _classicTouchMenu.Close();" = "if (!_classicTouchMenu.Visible)`n                    _classicTouchMenu.Close();"
})

Update-ClientFile 'Client.Main/Controls/UI/Game/Hud/Classic/TouchMenuControl.cs' ([ordered]@{
    'new MenuEntry("Forge", "Interface/DH/mi_menu_forge.OZP", null)' = 'new MenuEntry("Personaje", "Interface/DH/mi_menu_allocate.OZP", () => OpenWorldPanel(scene => scene.ToggleTouchCharacter()))'
    'new MenuEntry("Guide", "Interface/DH/mi_menu_guide.OZP", null)' = 'new MenuEntry("Mapa", "Interface/DH/mi_menu_guide.OZP", () => OpenWorldPanel(scene => scene.ToggleTouchMap()))'
    'new MenuEntry("Allocate",' = 'new MenuEntry("Maestria",'
    'new MenuEntry("Friend",' = 'new MenuEntry("Amigos",'
    'new MenuEntry("Skill",' = 'new MenuEntry("Habilidades",'
    'new MenuEntry("Mail",' = 'new MenuEntry("Correo",'
    'new MenuEntry("Potions",' = 'new MenuEntry("Pociones",'
    'new MenuEntry("Settings",' = 'new MenuEntry("Ajustes",'
    'new MenuEntry("Exit",' = 'new MenuEntry("Salir",'
    '_entries[i].Label == "Potions"' = '_entries[i].Label == "Pociones"'
    '"Do you want to exit the game?"' = '"¿Querés salir del juego?"'
    '        public void Close()' = @'
        private void OpenWorldPanel(Action<GameScene> toggle)
        {
            Close();
            if (Scene is GameScene scene)
                MuGame.ScheduleOnMainThread(() => toggle(scene));
        }

        public void Close()
'@
    '                    // Labels are intentionally omitted because the mobile icons are explicit.' = @'
                    if (font != null)
                    {
                        const float scale = 0.55f;
                        var label = _entries[i].Label;
                        var labelWidth = font.MeasureString(label).X * scale;
                        var labelPosition = new Vector2(rect.Center.X - labelWidth / 2f, rect.Bottom - 2f);
                        DrawOutlined(sb, font, label, labelPosition, scale, Color.White * fa, 1);
                    }
'@
})
