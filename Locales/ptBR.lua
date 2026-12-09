local addonName, QS = ...

-- Português (ptBR): guia inicial. A interface usa o inglês (enUS) até que as demais cadeias sejam traduzidas.
-- Gancho de voz: QS:RegisterGuideAudio("ptBR", etapa, soundKitOuCaminhoDoArquivo)
QS.GuideTexts.ptBR = {
    ui = { title = "QuestScope - Guia Inicial", back = "Voltar", next = "Avançar", skip = "Pular", finish = "Concluir", try = "Experimentar" },
    steps = {
        { title = "Bem-vindo ao QuestScope",
          body = "O QuestScope é um conjunto modular de ferramentas de missões: rastreador, planejador de níveis por zona, camadas de mapa, seta de navegação, tela de cadeias de missões e mais. Este guia rápido mostra o caminho. Você pode reiniciá-lo a qualquer momento com /qs guide." },
        { title = "Tudo fica em /qs",
          body = "Digite /qs para abrir a janela de configurações. A aba Recursos tem um interruptor e um cartão tutorial para cada módulo, então você executa só o que precisa. A aba Aparência permite escolher o estilo Blizzard ou Minimalista, ocultar em combate e o Modo RPG.", command = "" },
        { title = "O Rastreador de Objetivos",
          body = "O rastreador agrupa suas missões por zona, colore pela dificuldade e anima as barras de progresso. Use a caixa de busca e o menu de filtros (inclusive \"Nesta zona\") e clique na engrenagem para as configurações. O rastreador padrão da Blizzard volta com um clique nas configurações.", command = "tracker" },
        { title = "Camadas de mapa e a seta",
          body = "Doadores de missões, entregas e áreas de objetivo aparecem no mapa-múndi e no minimapa. Clique no ícone de uma missão no mapa para abrir um cartão flutuante com requisitos, progresso ao vivo e recompensas; depois use \"Ir com a seta\".", command = "map" },
        { title = "Chronicle e The Atlas",
          body = "O Chronicle planeja as missões da sua zona atual nível a nível, explica por que uma missão foi ignorada (raça, classe, pré-requisitos) e pode entregar rotas ao Shortest Path Forever. O Atlas desenha cadeias inteiras de missões e mostra o que você pode pegar agora. O Modo RPG esconde etapas futuras e spoilers.", command = "chronicle" },
        { title = "Busca de NPCs e Verificação de Masmorras",
          body = "Procure instrutores, vendedores e serviços por nome ou título e siga a seta até eles. Com o Syndicator instalado, você também vê quantos itens possui. Perto da entrada de uma masmorra, a Verificação de Masmorras avisa sobre missões que você ainda não pegou.", command = "npc" },
        { title = "Suporte a controle",
          body = "Com um controle conectado, as janelas do QuestScope funcionam sem mouse. Segure LB+RB e pressione Cima para focar o rastreador, use o direcional para andar entre as missões e a engrenagem, A/Xis para ativar e X/Quadrado para abrir as configurações." },
        { title = "Tudo pronto!",
          body = "É só isso para começar. Abra /qs quando quiser ligar ou desligar módulos, e /qs help lista todos os comandos. Boa sorte!" },
    },
}
