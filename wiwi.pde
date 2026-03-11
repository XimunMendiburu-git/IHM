import gab.opencv.*;
import processing.video.*;
import java.awt.*;
import java.io.File;
import oscP5.*;
import netP5.*;

// --- VARIABLES SYSTEME ---
Runtime rt = Runtime.getRuntime();
boolean actionExecutee = false;

OscP5 oscP5;
NetAddress adresseDistante;
int sessionID = 1;

Capture video;
OpenCV opencv;
PImage imgGradient, videoRotated;

boolean afficherMenu = false;
ArrayList<ArrayList<PVector>> bibliotheque = new ArrayList<ArrayList<PVector>>();
ArrayList<String> nomsFichiers = new ArrayList<String>();
ArrayList<String> nomsFormes = new ArrayList<String>();
ArrayList<PVector> traceActuel = new ArrayList<PVector>();

PVector posLissee = new PVector(0, 0);
float lissage = 0.15;
int indexRef = 0;
int frameApercu = 0;
float seuilSensibilite = 9;

String meilleurMatch = "En attente...";
float scoreSimilitude = 0;

// --- COULEURS INTERFACE ---
color colBleu = color(0, 150, 255);
color colVert = color(0, 255, 100);
color colJaune = color(255, 200, 0);

void setup() {
  size(640, 520);
  chargerGestesDepuisDossier();
  oscP5 = new OscP5(this, 12000); // Port local
  adresseDistante = new NetAddress("127.0.0.1", 3333);
  String[] cameras = Capture.list();
  if (cameras.length > 0) {
    // Utilisation de cameras[2] comme dans ton code original
    video = new Capture(this, 640, 480, cameras[2]);
    video.start();
  }

  opencv = new OpenCV(this, 640, 480);
  imgGradient = createImage(640, 480, RGB);
  videoRotated = createImage(640, 480, RGB);
}

// ... (Imports et variables inchangés au début)

void draw() {
  if (video.available()) {
    video.read();

    // 1. Inversion vidéo 180°
    videoRotated.loadPixels();
    video.loadPixels();
    for (int i = 0; i < video.pixels.length; i++) {
      videoRotated.pixels[video.pixels.length - 1 - i] = video.pixels[i];
    }
    videoRotated.updatePixels();

    // 2. Traitement Gradient
    opencv.loadImage(videoRotated);
    opencv.gray();
    opencv.blur(3);
    PImage gray = opencv.getSnapshot();
    imgGradient.loadPixels();
    gray.loadPixels();
    for (int i = 0; i < gray.pixels.length; i++) {
      int x = i % gray.width;
      int y = i / gray.width;
      if (x > 0 && x < gray.width-1 && y > 0 && y < gray.height-1) {
        float dx = brightness(gray.pixels[i+1]) - brightness(gray.pixels[i-1]);
        float dy = brightness(gray.pixels[i+gray.width]) - brightness(gray.pixels[i-gray.width]);
        imgGradient.pixels[i] = (sqrt(dx*dx + dy*dy) > seuilSensibilite) ? color(255) : color(0);
      }
    }
    imgGradient.updatePixels();

    background(15);
    tint(120);
    image(videoRotated, 0, 0);
    noTint();

    // 3. Acquisition du doigt
    opencv.loadImage(imgGradient);
    ArrayList<Contour> contours = opencv.findContours();
    boolean doigtDetecteActuellement = false;

    if (contours.size() > 0) {
      Contour meilleurContour = null;
      float maxSurface = 0;
      for (Contour c : contours) {
        float s = c.area();
        if (s > maxSurface) {
          maxSurface = s;
          meilleurContour = c;
        }
      }

      if (meilleurContour != null && maxSurface > 100) {
        doigtDetecteActuellement = true;
        Rectangle r = meilleurContour.getBoundingBox();
        float cibleX = r.x + r.width/2;
        float cibleY = r.y;

        // --- GESTION DU LISSAGE ET TUIO ---
        if (traceActuel.size() == 0) {
          posLissee.set(cibleX, cibleY); // Téléportation au départ
        } else {
          posLissee.x = lerp(posLissee.x, cibleX, lissage);
          posLissee.y = lerp(posLissee.y, cibleY, lissage);
        }

        // ENVOI TUIO : Position actuelle lissée
        envoyerTuio(posLissee.x, posLissee.y, true);

        // Feedback Visuel
        fill(colVert); noStroke();
        ellipse(posLissee.x, posLissee.y, 10, 10);
        noFill(); stroke(colVert, 150); strokeWeight(2);
        ellipse(posLissee.x, posLissee.y, 20 + sin(frameCount*0.2)*5, 20 + sin(frameCount*0.2)*5);

        // Ajout au tracé local
        if (traceActuel.size() == 0 || dist(posLissee.x, posLissee.y, traceActuel.get(traceActuel.size()-1).x, traceActuel.get(traceActuel.size()-1).y) > 2) {
          traceActuel.add(new PVector(posLissee.x, posLissee.y));
        }
      }
    }

    // Si on ne détecte rien, on envoie le signal de retrait à Java
    if (!doigtDetecteActuellement) {
      envoyerTuio(0, 0, false);
    }

    // Reconnaissance interne Processing
    calculerMeilleurMatch(doigtDetecteActuellement);

    // 4. Dessin Modèle et Tracé (UI)
    dessinerVuesModeles();
    
    // 5. Interface UI
    desinerInterface(doigtDetecteActuellement);
  }
}

// Fonction utilitaire pour le dessin des modèles
void dessinerVuesModeles() {
    if (bibliotheque.size() > 0) {
      ArrayList<PVector> ref = bibliotheque.get(indexRef);
      stroke(colVert, 80); noFill();
      beginShape();
      for (PVector p : ref) vertex(p.x, p.y);
      endShape();

      frameApercu = (frameApercu + 1) % ref.size();
      fill(colJaune); noStroke();
      ellipse(ref.get(frameApercu).x, ref.get(frameApercu).y, 12, 12);
    }

    stroke(colBleu); strokeWeight(4); noFill();
    beginShape();
    for (PVector p : traceActuel) vertex(p.x, p.y);
    endShape();
}


void envoyerTuio(float x, float y, boolean actif) {
  // 1. Message ALIVE (Liste des IDs actifs)
  OscMessage alive = new OscMessage("/tuio/2Dcur");
  alive.add("alive");
  if (actif) {
    alive.add(sessionID); // Le doigt est présent
  }
  // Si !actif, on n'ajoute rien : cela signifie "remove" pour le récepteur Java
  oscP5.send(alive, adresseDistante);

  // 2. Message SET (Position - uniquement si actif)
  if (actif) {
    OscMessage set = new OscMessage("/tuio/2Dcur");
    set.add("set");
    set.add(sessionID);
    set.add(x / 640.0); // Normalisation 0.0 - 1.0
    set.add(y / 480.0);
    set.add(0.0); // mX (vitesse)
    set.add(0.0); // mY
    set.add(0.0); // maccel
    oscP5.send(set, adresseDistante);
  }

  // 3. Message FSEQ (Fin de séquence / Frame ID)
  OscMessage fseq = new OscMessage("/tuio/2Dcur");
  fseq.add("fseq");
  fseq.add(frameCount);
  oscP5.send(fseq, adresseDistante);
}

void desinerInterface(boolean detecte) {
  noStroke();
  fill(25);
  rect(0, 480, width, 40);
  fill(detecte ? colVert : color(255, 50, 50));
  ellipse(20, 500, 10, 10);
  fill(200);
  textSize(12);
  textAlign(LEFT, CENTER);
  text(detecte ? "TRACKING" : "NO FINGER", 35, 500);

  float scoreW = 150;
  fill(50);
  rect(130, 492, scoreW, 16, 8);
  color colScore = lerpColor(color(255, 50, 50), colVert, scoreSimilitude);
  fill(colScore);
  rect(130, 492, scoreW * scoreSimilitude, 16, 8);
  fill(255);
  textAlign(CENTER, CENTER);
  text("SIMILARITÉ: " + (int)(scoreSimilitude*100) + "%", 130 + scoreW/2, 500);

  textAlign(LEFT, CENTER);
  text("RECONNU: " + meilleurMatch.toUpperCase(), 300, 500);
  textAlign(RIGHT, CENTER);
  text("MENU [M] | CLEAR [C]", width-20, 500);

  if (nomsFormes.size() > 0 && !afficherMenu) {
    fill(0, 150);
    noStroke();
    rect(width/2 - 120, 10, 240, 40, 20);
    fill(colJaune);
    textSize(18);
    textAlign(CENTER, CENTER);
    text(nomsFormes.get(indexRef), width/2, 30);
  }

  if (afficherMenu) {
    fill(10, 235);
    rect(0, 0, width, height);
    fill(255);
    textSize(22);
    textAlign(CENTER);
    text("BIBLIOTHÈQUE", width/2, 50);
    int colonnes = 4;
    int espacement = (width - 100) / colonnes;
    for (int i = 0; i < bibliotheque.size(); i++) {
      int col = i % colonnes;
      int lig = i / colonnes;
      float vx = 50 + col * espacement + espacement/2;
      float vy = 110 + lig * 110;
      pushMatrix();
      translate(vx, vy);
      stroke(indexRef == i ? colJaune : 50);
      fill(20);
      rect(-45, -35, 90, 70, 8);
      stroke(colVert);
      noFill();
      beginShape();
      for (PVector p : bibliotheque.get(i)) vertex(map(p.x, 0, 640, -35, 35), map(p.y, 0, 480, -25, 25));
      endShape();
      fill(255);
      textSize(11);
      text(nomsFormes.get(i), 0, 50);
      popMatrix();
    }
  }
}

void calculerMeilleurMatch(boolean doigtPresent) {
  if (traceActuel.size() < 10) return;

  ArrayList<PVector> candidat = normaliserGeste(new ArrayList<PVector>(traceActuel));
  float minDistanceGlobale = Float.MAX_VALUE;
  int indexGagnant = -1;

  for (int i = 0; i < bibliotheque.size(); i++) {
    ArrayList<PVector> modele = normaliserGeste(new ArrayList<PVector>(bibliotheque.get(i)));
    float d = calculerDistancePoints(candidat, modele);
    if (d < minDistanceGlobale) {
      minDistanceGlobale = d;
      indexGagnant = i;
    }
  }

  if (indexGagnant != -1) {
    meilleurMatch = nomsFormes.get(indexGagnant);
    scoreSimilitude = constrain(map(minDistanceGlobale, 0.50, 0.10, 0, 1), 0, 1);
  }

  // --- DECLENCHEMENT ACTION ---
  if (meilleurMatch.equalsIgnoreCase("Music") && scoreSimilitude > 0.6 && !doigtPresent && !actionExecutee) {
    try {
      println("SUCCÈS : Music détecté.");
      rt.exec("C:\\Program Files\\Mozilla Firefox\\firefox.exe https://tinyurl.com/yc955d26");
      actionExecutee = true;
    }
    catch (Exception e) {
      println("Erreur Firefox : " + e.getMessage());
    }
  }
}

ArrayList<PVector> normaliserGeste(ArrayList<PVector> pts) {
  PVector centre = new PVector(0, 0);
  for (PVector p : pts) centre.add(p);
  centre.div(pts.size());

  float angle = atan2(pts.get(0).y - centre.y, pts.get(0).x - centre.x);
  ArrayList<PVector> result = new ArrayList<PVector>();
  for (PVector p : pts) {
    float tx = p.x - centre.x;
    float ty = p.y - centre.y;
    float rx = tx * cos(-angle) - ty * sin(-angle);
    float ry = tx * sin(-angle) + ty * cos(-angle);
    result.add(new PVector(rx / 100.0, ry / 100.0));
  }
  return result;
}

float calculerDistancePoints(ArrayList<PVector> t1, ArrayList<PVector> t2) {
  float sommeDist = 0;
  for (PVector p : t1) {
    float dMin = Float.MAX_VALUE;
    for (PVector pm : t2) {
      float d = dist(p.x, p.y, pm.x, pm.y);
      if (d < dMin) dMin = d;
    }
    sommeDist += dMin;
  }
  return sommeDist / t1.size();
}

void chargerGestesDepuisDossier() {
  File dir = new File(sketchPath("data"));
  File[] files = dir.listFiles();
  if (files != null) {
    for (File f : files) {
      if (f.getName().endsWith(".gdata")) {
        ArrayList<PVector> geste = new ArrayList<PVector>();
        String nomForme = "Inconnu";
        String[] lignes = loadStrings(f.getAbsolutePath());
        for (String l : lignes) {
          if (l.startsWith("name::")) nomForme = l.split("::")[1].trim();
          if (l.startsWith("pts::")) {
            String[] p = split(l, "::");
            geste.add(new PVector(640 - (float(p[1].trim()) * 640), float(p[2].trim()) * 480));
          }
        }
        if (geste.size() > 0) {
          bibliotheque.add(geste);
          nomsFichiers.add(f.getName());
          nomsFormes.add(nomForme);
        }
      }
    }
  }
}

void keyPressed() {
  if (key == 'm' || key == 'M') afficherMenu = !afficherMenu;
  if (key == 'c' || key == 'C') {
    traceActuel.clear();
    meilleurMatch = "En attente...";
    scoreSimilitude = 0;
    actionExecutee = false;
  }
  if (key == CODED) {
    if (keyCode == RIGHT && indexRef < bibliotheque.size()-1) indexRef++;
    if (keyCode == LEFT && indexRef > 0) indexRef--;
    traceActuel.clear();
  }
}

void mouseDragged() {
  if (mouseY < 480) seuilSensibilite = map(mouseX, 0, width, 5, 80);
}
